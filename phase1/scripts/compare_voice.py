"""Apple が OS に同梱する Siri 音声の見本と、同じ文を合成した音声を比べる。

実行: uv run --no-project --python 3.12 --with librosa python phase1/scripts/compare_voice.py
MFCC 距離が小さいほど声質が近い。見本と同名の音声が最小なら合格(終了コード 0)。
"""
import subprocess, sys, tempfile
from pathlib import Path
import librosa, numpy as np

TEXT = "空の色は沈む太陽とともに薄れていき、やがて暗くなった夜空には星が美しくきらめき始めます。"
ROOT = Path(__file__).resolve().parent.parent
PREVIEWS = Path("/System/Library/PrivateFrameworks/SiriTTSService.framework/Resources/VoicePreviews")
SR = 16000

def load(path):
    y, _ = librosa.load(path, sr=SR)
    y, _ = librosa.effects.trim(y, top_db=40)
    y = y / np.sqrt(np.mean(y**2))
    mfcc = librosa.feature.mfcc(y=y, sr=SR, n_mfcc=20, n_fft=512, hop_length=160)[1:]
    f0 = librosa.yin(y, fmin=60, fmax=500, sr=SR, frame_length=1024, hop_length=160)
    level = librosa.feature.rms(y=y, frame_length=1024, hop_length=160)[0]
    n = min(len(f0), len(level))
    return mfcc, float(np.median(f0[:n][level[:n] > 0.5]))

with tempfile.TemporaryDirectory() as tmp:
    tmp, data = Path(tmp), {}
    for name in ("sakura", "hiro", "o-ren", "hattori"):
        subprocess.run([ROOT / "build/sirivoice-probe", "say", "-v", name, "-o", tmp / f"{name}.wav", "--", TEXT],
                       check=True, stderr=subprocess.DEVNULL)
        data[name] = load(tmp / f"{name}.wav")
    subprocess.run(["say", "-v", "Kyoko", "-o", tmp / "kyoko.wav", "--data-format=LEI16@48000", TEXT], check=True)
    data["kyoko(標準TTS)"] = load(tmp / "kyoko.wav")
    ok = True
    for ref in ("sakura", "hiro"):
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@48000", "-c", "1", PREVIEWS / f"ja-JP_{ref}.caf", tmp / "ref.wav"], check=True)
        mfcc, f0 = load(tmp / "ref.wav")
        print(f"見本 {ref} (F0 中央値 {f0:.0f}Hz)")
        rows = []
        for name, (m, f) in data.items():
            cost, path = librosa.sequence.dtw(mfcc, m)
            rows.append((cost[-1, -1] / len(path), name, f))
        for d, name, f in sorted(rows):
            print(f"  MFCC距離 {d:6.1f}  F0 {f:4.0f}Hz  {name}")
        ok &= min(rows)[1] == ref
print("合格" if ok else "不合格")
sys.exit(not ok)
