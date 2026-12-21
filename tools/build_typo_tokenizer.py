#!/usr/bin/env python3
"""Build Sorekana's read-only Unigram trie from the selected model tokenizer."""
import argparse
import json
import struct
from pathlib import Path


def convert(source, output, *, encdec=False):
    document = json.loads(source.read_text())
    model = document['model']
    vocab = model['vocab']
    assert model['type'] == 'Unigram' and model['unk_id'] == 0 and model['byte_fallback']
    if encdec:
        assert document['pre_tokenizer'] is None
        assert document['normalizer'] == {'type': 'Sequence', 'normalizers': [
            {'type': 'Replace', 'pattern': {'Regex': r'(?<!\n)^'}, 'content': '▁'},
            {'type': 'Replace', 'pattern': {'Regex': ' '}, 'content': '▁'}]}
        assert [vocab[i][0] for i in range(8)] == [
            '<unk>', '<s>', '</s>', '<MASK|LLM-jp>', '<PAD|LLM-jp>',
            '<CLS|LLM-jp>', '<SEP|LLM-jp>', '<EOD|LLM-jp>']
        byte_offset = 8
    else:
        assert document['normalizer'] is None
        assert document['pre_tokenizer'] == {'type': 'Metaspace', 'replacement': '▁', 'prepend_scheme': 'never', 'split': False}
        assert [vocab[i][0] for i in range(7)] == ['<unk>', '<s>', '</s>', '<pad>', '<sep>', '<mask>', '<cls>']
        byte_offset = 15
    assert all(vocab[byte_offset + i][0] == f'<0x{i:02X}>' for i in range(256))
    start = byte_offset + 256
    nodes = [({}, -1, 0.0)]
    for index, (token, score) in enumerate(vocab[start:], start):
        node = 0
        for byte in token.encode():
            children = nodes[node][0]
            if byte not in children:
                children[byte] = len(nodes)
                nodes.append(({}, -1, 0.0))
            node = children[byte]
        if nodes[node][1] != -1:
            raise ValueError(f'Duplicate token {index}')
        nodes[node] = (nodes[node][0], index, score)
    edges = []
    with output.open('wb') as handle:
        handle.write(struct.pack('<8sIId', b'SKUNI001', len(nodes), sum(len(n[0]) for n in nodes), min(v[1] for v in vocab) - 10.0))
        for children, index, score in nodes:
            handle.write(struct.pack('<IIid', len(edges), len(children), index, score))
            edges.extend(sorted(children.items()))
        for byte, child in edges:
            handle.write(struct.pack('<BI', byte, child))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--encdec', action='store_true')
    args = parser.parse_args()
    convert(args.source, args.output, encdec=args.encdec)
