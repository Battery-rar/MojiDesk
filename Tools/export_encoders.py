"""Offline conversion after downloading the pinned OFA-Sys snapshot (see Docs/Indexing.md)."""
from pathlib import Path
import hashlib
import json
import shutil
import sys
import numpy as np
import torch
import coremltools as ct
from transformers import ChineseCLIPConfig, ChineseCLIPModel, BertTokenizer

root = Path(__file__).resolve().parent.parent
source = root / ".build/cnclip"
target = root / "MojiDeck/Indexing/Models"
target.mkdir(exist_ok=True)
weights = source / "pytorch_model.bin"
with weights.open("rb") as f:
    assert hashlib.file_digest(f, "sha256").hexdigest() == "7b7b583c210c867410bc6bdb8a55fe14eec62999e0a9ea31ff222dc501f9cfbe"
torch.set_num_threads(4)
config = ChineseCLIPConfig.from_json_file(source / "config.json")
model = ChineseCLIPModel(config).eval()
state = torch.load(weights, map_location="cpu", weights_only=True)
for part in ("vision_model", "text_model"):
    del state[part + ".embeddings.position_ids"]
model.load_state_dict(state, strict=True)
del state

class ImageEncoder(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.encoder = model.vision_model
        self.projection = model.visual_projection
        settings = json.loads((source / "preprocessor_config.json").read_text())
        self.register_buffer("mean", torch.tensor(settings["image_mean"]).view(1,3,1,1))
        self.register_buffer("std", torch.tensor(settings["image_std"]).view(1,3,1,1))

    def forward(self, pixels):
        return self.projection(self.encoder((pixels - self.mean) / self.std, return_dict=False)[1])

class TextEncoder(torch.nn.Module):
    def __init__(self):
        super().__init__()
        self.encoder = model.text_model
        self.projection = model.text_projection

    def forward(self, tokens):
        # The default float32 minimum overflows in float16. A finite mask avoids 0 * -inf.
        mask = (tokens == 0).float()[:, None, None, :] * -10000.0
        hidden = self.encoder.encoder(self.encoder.embeddings(input_ids=tokens),
                                      attention_mask=mask, return_dict=False)[0]
        return self.projection(hidden[:, 0, :])

@torch.no_grad()
def export(name, encoder, x, spec):
    traced = torch.jit.trace(encoder.eval(), x, check_trace=False)
    ml = ct.convert(traced, inputs=[spec], outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
                    convert_to="mlprogram", minimum_deployment_target=ct.target.macOS14,
                    compute_precision=ct.precision.FLOAT16, skip_model_load=True)
    opt = ct.optimize.coreml
    settings = opt.OptimizationConfig(global_config=opt.OpLinearQuantizerConfig(
        mode="linear_symmetric", dtype="int8", weight_threshold=1024))
    result = opt.linear_quantize_weights(ml, config=settings)
    result.author = "OFA-Sys / Chinese-CLIP (converted for MojiDeck)"
    result.version = "36e679e-int8-v1"
    result.save(str(target / (name + ".mlpackage")))
    print("Exported", name, flush=True)

parts = set(sys.argv[1:] or ["text", "image"])
if "text" in parts:
    shutil.copyfile(source / "vocab.txt", target / "ChineseCLIPVocab.txt")
    tokenizer = BertTokenizer(vocab_file=str(source / "vocab.txt"))
    tokens = tokenizer("开心庆祝", padding="max_length", max_length=52, return_tensors="pt").input_ids.int()
    print(tokens)
    export("DeckText", TextEncoder(), tokens, ct.TensorType(name="tokens", shape=tokens.shape, dtype=np.int32))
if "image" in parts:
    x = torch.zeros((1, 3, 224, 224))
    export("DeckImage", ImageEncoder(), x, ct.ImageType(name="pixels", shape=x.shape,
                                                       scale=1/255.0, color_layout=ct.colorlayout.RGB))
