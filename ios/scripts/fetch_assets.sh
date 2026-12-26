#!/usr/bin/env bash
# Download runtime models and the sherpa-onnx iOS xcframework for building the sample app.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
RES="$ROOT/Resources"
FW="$ROOT/Frameworks"
mkdir -p "$RES/asr" "$RES/punct" "$RES/diar" "$RES/emb" "$FW" "$ROOT/.download"

dl() { # url dest
  if [ ! -s "$2" ]; then
    curl -L --retry 4 --retry-delay 3 -o "$2.part" "$1"
    mv "$2.part" "$2"
  fi
}

# 1) sherpa-onnx iOS xcframework (sherpa-onnx shared + onnxruntime static)
dl "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v2.0.4-ios-shared-onnxruntime-static.xcframework.zip" "$ROOT/.download/sherpa-ios.zip"
rm -rf "$FW/SherpaOnnxC.xcframework"
unzip -q -o "$ROOT/.download/sherpa-ios.zip" -d "$FW"
ls "$FW"

# 2) Streaming English ASR: Kroko 2025-08-06 (encoder/decoder/joiner/tokens)
BASE="https://huggingface.co/Banafo/Kroko-ASR/resolve/main"
# try GitHub mirror first via sherpa-onnx release archive
dl "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06.tar.bz2" "$ROOT/.download/kroko.tar.bz2"
tar -xjf "$ROOT/.download/kroko.tar.bz2" -C "$ROOT/.download"
cp "$ROOT/.download/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/encoder.onnx" "$RES/asr/encoder.onnx"
cp "$ROOT/.download/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/decoder.onnx" "$RES/asr/decoder.onnx"
cp "$ROOT/.download/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/joiner.onnx" "$RES/asr/joiner.onnx"
cp "$ROOT/.download/sherpa-onnx-streaming-zipformer-en-kroko-2025-08-06/tokens.txt" "$RES/asr/tokens.txt"

# 3) English online punctuation (int8)
dl "https://github.com/k2-fsa/sherpa-onnx/releases/download/punctuation-models/sherpa-onnx-online-punct-en-2024-08-06.tar.bz2" "$ROOT/.download/punct.tar.bz2"
tar -xjf "$ROOT/.download/punct.tar.bz2" -C "$ROOT/.download"
cp "$ROOT/.download/sherpa-onnx-online-punct-en-2024-08-06/model.int8.onnx" "$RES/punct/model.int8.onnx"
cp "$ROOT/.download/sherpa-onnx-online-punct-en-2024-08-06/bpe.vocab" "$RES/punct/bpe.vocab"

# 4) pyannote segmentation 3.0 (int8) for local diarization
dl "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2" "$ROOT/.download/diar.tar.bz2"
tar -xjf "$ROOT/.download/diar.tar.bz2" -C "$ROOT/.download"
cp "$ROOT/.download/sherpa-onnx-pyannote-segmentation-3-0/model.int8.onnx" "$RES/diar/model.int8.onnx"

# 5) ERes2Net English speaker embedding (voiceprint enrollment + user detection)
dl "https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-recongition-models/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx" "$RES/emb/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx"

echo "== assets ready =="
du -sh "$RES"/* "$FW"/*
