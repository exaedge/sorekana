#!/usr/bin/env python3
"""Convert the pinned 35M kana-kanji model to the bundled INT8 Core ML assets."""
import argparse
import hashlib
import json
from pathlib import Path
import shutil
import sys

import coremltools as ct
import torch
import torch.nn.functional as F
from safetensors.torch import load_file

from build_typo_tokenizer import convert as build_trie

PROJECT = Path(__file__).resolve().parents[1]
REVISION = '91a8f2751d3313e63143edbf1055d47b620fab87'
SOURCE_HASHES = {
    'LICENSE': 'cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30',
    'config.json': '37290e696fb1fc27f500dd7de3a63457d120dcd8ef7da7a23dfa7db10920ddb0',
    'kana_vocab.json': '5d4dfbae43bbfc70da26aea2694b142b4e388d0a7ff6f5d046666502375d8956',
    'model.safetensors': 'c6e0160b1162be53eb9c92f0c1e78c07c581282bd05c1580b7c3518e639774b9',
    'modeling_encdec.py': '3d7f1663b96badd537d0583e080cdf9b522ee117526890272728436e1cf7ec27',
    'tokenization_encdec.py': '8a31247e3ab1a7510e94ccf5c44dbf88fc91f930416f7f334279e02e012bfdd9',
    'tokenizer.json': '6d804aeab065cc26249984a45801e2fc9af7e45b6b28181b21cc911607944557',
    'tokenizer_cont.json': 'b7ddfd3b83def970cc0938abf73e8cfd55fb9ecfb10992a60582702e5ed13d7e',
}
NOTICE = 'kanakanji-encdec-35m — yuuki14202028, Apache-2.0\nSource: https://huggingface.co/yuuki14202028/kanakanji-encdec-35m/tree/91a8f2751d3313e63143edbf1055d47b620fab87\nAdaptation by ExaEdge: converted to Core ML (FP16 computation, INT8 weight compression); split encoder and decoder and explicit KV cache, tokenizer trie and vocabulary generated from the source.\nThe decoder and tokenizer were derived by the upstream author from llm-jp/llm-jp-3-150m (Apache-2.0).\nhttps://huggingface.co/llm-jp/llm-jp-3-150m\nSee accompanying LICENSE.\n'


def attention(query, key, value, attn_mask=None, dropout_p=0, is_causal=False, scale=None, enable_gqa=False):
    if enable_gqa:
        from modeling_encdec import repeat_kv
        key, value = repeat_kv(key, 2), repeat_kv(value, 2)
    scores = (query @ key.transpose(-1, -2)) * (0.125 if scale is None else scale)
    if is_causal:
        mask = torch.arange(query.shape[-2])[:, None] >= torch.arange(key.shape[-2])[None, :]
        scores = scores.masked_fill(~mask, -1e4)
    if attn_mask is not None:
        scores = scores.masked_fill(~attn_mask, -1e4)
    return scores.softmax(-1) @ value


class Encoder(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model

    def forward(self, kana):
        cross = self.model.encode_kana(kana)
        return torch.stack([part for pair in cross.values() for part in pair], dim=1)


class CachedDecoder(torch.nn.Module):
    def __init__(self, model):
        super().__init__()
        self.model = model
        self.cross_layers = model.cfg.cross_layers

    def forward(self, ids, past, cross, gate):
        batch, size = ids.shape
        past_length = past.shape[3]
        positions = torch.arange(size).unsqueeze(0).expand(batch, -1) + past_length - 1
        # An always-masked sentinel permits empty logical KV cache through Core ML.
        valid = (torch.arange(past_length + size) > 0).unsqueeze(0).expand(batch, -1)
        caches = [(past[:, i], past[:, i+1]) for i in range(0, 12, 2)]
        cross_kv = {layer: (cross[:, 2*i], cross[:, 2*i+1]) for i, layer in enumerate(self.cross_layers)}
        hidden, present = self.model(ids, past_key_values=caches, cross_kv=cross_kv,
                                     cross_active_mask=gate, attention_mask=valid, position_ids=positions,
                                     use_cache=True, return_hidden=True)
        logits = self.model.lm_head(hidden[:, -1, :])
        return logits, torch.stack([part for pair in present for part in pair], dim=1)


def export(model, wrapper, args, output_names, name, destination):
    target = destination / f'{name}-fp16.mlpackage'
    dim = torch.export.Dim
    if name == 'encoder':
        shape = ({1: dim('kana_len', min=1, max=130)},)
    else:
        batch = dim('batch', min=1,max=10)
        seq = dim('seq', min=1,max=260)
        cache = dim('cache', min=1,max=384)
        kana = dim('kana_len', min=1,max=130)
        shape = ({0:batch,1:seq},{0:batch,3:cache},{0:batch,3:kana},{0:batch,1:seq})
    with torch.no_grad():
        exported = torch.export.export(wrapper(model).eval(), args, dynamic_shapes=shape)
    exported = exported.run_decompositions({})
    for node in exported.graph.nodes:
        if node.target == torch.ops.aten.__and__.Tensor:
            node.target = torch.ops.aten.bitwise_and.Tensor
    exported.graph_module.recompile()
    output = ct.convert(exported, convert_to='mlprogram',
                        outputs=[ct.TensorType(name=n) for n in output_names],
                        minimum_deployment_target=ct.target.iOS18,
                        compute_precision=ct.precision.FLOAT16, skip_model_load=True)
    output.save(str(target))
    print('SAVED', target, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--source', type=Path, default=PROJECT / '.local/models/kanakanji-encdec-35m-91a8f275')
    parser.add_argument('--output', type=Path, default=PROJECT / '.local/models/kanakanji-encdec-35m-coreml-int8')
    args = parser.parse_args()
    source = args.source.resolve()
    destination = args.output.resolve()
    for name, expected in SOURCE_HASHES.items():
        with (source / name).open('rb') as handle:
            if hashlib.file_digest(handle, 'sha256').hexdigest() != expected:
                raise ValueError(f'Upstream digest mismatch: {name}')
    destination.mkdir(parents=True, exist_ok=False)
    sys.path.insert(0, str(source))
    from modeling_encdec import EncDecConfig, EncDecKKCModel

    torch.set_num_threads(4)
    torch.set_num_interop_threads(1)
    F.scaled_dot_product_attention = attention
    cfg = EncDecConfig.load(source / 'config.json')
    model = EncDecKKCModel(cfg).eval()
    missing, unexpected = model.load_state_dict(load_file(str(source / 'model.safetensors')), strict=False)
    if unexpected or set(missing) - {'lm_head.weight'}:
        raise ValueError((missing, unexpected))
    if cfg.tie_word_embeddings:
        model.lm_head.weight = model.embed_tokens.weight
    export(model, Encoder, (torch.ones((1, 5), dtype=torch.int32),), ['cross'], 'encoder', destination)
    export(model, CachedDecoder,
           (torch.ones((2, 4), dtype=torch.int32), torch.zeros((2, 12, 4, 3, 64)),
            torch.zeros((2, 6, 4, 5, 64)), torch.ones((2, 4))),
           ['logits', 'present'], 'decoder', destination)
    for name in ('encoder', 'decoder'):
        original = ct.models.MLModel(str(destination / f'{name}-fp16.mlpackage'), skip_model_load=True)
        config = ct.optimize.coreml.OpLinearQuantizerConfig(dtype='int8', granularity='per_channel', weight_threshold=2048)
        compressed = ct.optimize.coreml.linear_quantize_weights(original, ct.optimize.coreml.OptimizationConfig(global_config=config))
        compressed.save(str(destination / f'{name}-int8.mlpackage'))
    build_trie(source / 'tokenizer.json', destination / 'tokenizer.bin', encdec=True)
    vocab = json.loads((source / 'tokenizer.json').read_text())['model']['vocab']
    (destination / 'vocab.json').write_text(json.dumps([word for word, _ in vocab], ensure_ascii=False))
    shutil.copy2(source / 'kana_vocab.json', destination / 'kana_vocab.json')
    shutil.copy2(source / 'LICENSE', destination / 'LICENSE')
    (destination / 'NOTICE.txt').write_text(NOTICE)
    files = {}
    for path in sorted(destination.rglob('*')):
        if path.is_file():
            with path.open('rb') as handle:
                files[str(path.relative_to(destination))] = hashlib.file_digest(handle, 'sha256').hexdigest()
    (destination / 'provenance.json').write_text(json.dumps({'revision': REVISION,
        'source_sha256': SOURCE_HASHES, 'torch': torch.__version__, 'coremltools': ct.__version__,
        'generated_sha256': files}, indent=2) + '\n')


if __name__ == '__main__':
    main()
