"""Write a small GGUF of DNA3.0's architecture with invented weights.

It translates nothing. `translate-engine.exe tiny.gguf --test-graphics` uses it
to compare every graphics shader with the CPU without the real model.
"""
import random
import struct
import sys

DIM, HIDDEN, HEADS, KV, HEAD = 256, 512, 2, 1, 256
KEYS, VALUES, STATE, LAYERS, VOCAB = 2, 16, 128, 4, 2816
INNER = VALUES * STATE
CONV = 2 * KEYS * STATE + INNER
F32, Q4_K, Q6_K = 0, 12, 14
rng = random.Random(107)


def half(value):
    return struct.pack("<e", value)


def matrix(kind, cols, rows):
    """Super-blocks of 256 columns with weights of about 1 / sqrt(cols)."""
    size = 1.0 / cols ** 0.5
    out = bytearray()
    for _ in range(rows * cols // 256):
        if kind == Q4_K:
            # Scales and minimums are 6 bits; code 7.5 is near zero.
            scale = size / 5 / 40
            out += half(scale) + half(scale * 7.5) + bytes(rng.choice((0x28, 0x2A, 0x6B, 0xA5)) for _ in range(12)) + rng.randbytes(128)
        else:
            out += rng.randbytes(192) + bytes(rng.randrange(20, 60) for _ in range(16)) + half(size / 18 / 40)
    return bytes(out)


def floats(n, middle, spread):
    return struct.pack(f"<{n}f", *(rng.gauss(middle, spread) for _ in range(n)))


def text(value):
    data = value.encode()
    return struct.pack("<Q", len(data)) + data


def main(path):
    tensors = [("token_embd.weight", (DIM, VOCAB), Q6_K), ("output_norm.weight", (DIM,), F32)]
    for layer in range(LAYERS):
        rows = [("attn_norm.weight", (DIM,), F32), ("post_attention_norm.weight", (DIM,), F32),
                ("ffn_gate.weight", (DIM, HIDDEN), Q4_K), ("ffn_up.weight", (DIM, HIDDEN), Q4_K),
                ("ffn_down.weight", (HIDDEN, DIM), Q6_K if layer % 2 else Q4_K)]
        if (layer + 1) % 4:
            rows += [("attn_qkv.weight", (DIM, CONV), Q4_K if layer % 2 else Q6_K), ("attn_gate.weight", (DIM, INNER), Q4_K),
                     ("ssm_out.weight", (INNER, DIM), Q4_K), ("ssm_conv1d.weight", (4, CONV), F32),
                     ("ssm_alpha.weight", (DIM, VALUES), Q4_K), ("ssm_beta.weight", (DIM, VALUES), Q4_K),
                     ("ssm_dt.bias", (VALUES,), F32), ("ssm_a", (VALUES,), F32), ("ssm_norm.weight", (STATE,), F32)]
        else:
            rows += [("attn_q.weight", (DIM, 2 * HEADS * HEAD), Q4_K), ("attn_k.weight", (DIM, KV * HEAD), Q4_K),
                     ("attn_v.weight", (DIM, KV * HEAD), Q6_K), ("attn_output.weight", (HEADS * HEAD, DIM), Q4_K),
                     ("attn_q_norm.weight", (HEAD,), F32), ("attn_k_norm.weight", (HEAD,), F32)]
        tensors += [(f"blk.{layer}.{name}", dims, kind) for name, dims, kind in rows]
    numbers = {
        "block_count": LAYERS, "nextn_predict_layers": 0, "context_length": 4096, "embedding_length": DIM,
        "feed_forward_length": HIDDEN, "attention.head_count": HEADS, "attention.head_count_kv": KV,
        "attention.key_length": HEAD, "attention.value_length": HEAD, "rope.dimension_count": 64,
        "full_attention_interval": 4, "ssm.conv_kernel": 4, "ssm.state_size": STATE, "ssm.group_count": KEYS,
        "ssm.time_step_rank": VALUES, "ssm.inner_size": INNER,
    }
    pairs = [text("general.architecture") + struct.pack("<I", 8) + text("qwen35")]
    pairs += [text("qwen35." + key) + struct.pack("<II", 4, value) for key, value in numbers.items()]
    pairs += [text("qwen35." + key) + struct.pack("<If", 6, value)
              for key, value in (("attention.layer_norm_rms_epsilon", 1e-6), ("rope.freq_base", 1e7))]
    pairs.append(text("tokenizer.ggml.tokens") + struct.pack("<IIQ", 9, 8, VOCAB) + b"".join(text(f"w{i}") for i in range(VOCAB)))
    directory, data = [], bytearray()
    for name, dims, kind in tensors:
        directory.append(text(name) + struct.pack(f"<I{len(dims)}QIQ", len(dims), *dims, kind, len(data)))
        if kind != F32:
            data += matrix(kind, *dims)
        elif name.endswith("ssm_a"):
            data += floats(VALUES, -0.05, 0.01)
        elif name.endswith("ssm_dt.bias"):
            data += floats(VALUES, -1, 0.5)
        elif "conv1d" in name:
            data += floats(dims[0] * dims[1], 0.3, 0.2)
        elif "_norm" in name and "attn_" in name and dims[0] == HEAD and not name.endswith(".attn_norm.weight"):
            data += floats(HEAD, 2, 0.4)  # large queries and keys, so that a wrong softmax shows
        else:
            data += floats(dims[0], 1, 0.2)
        data += bytes(-len(data) % 32)
    header = b"GGUF" + struct.pack("<IQQ", 3, len(tensors), len(pairs)) + b"".join(pairs) + b"".join(directory)
    with open(path, "wb") as file:
        file.write(header + bytes(-len(header) % 32) + data)


main(sys.argv[1])
