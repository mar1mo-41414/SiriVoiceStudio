"""実際の Siri 音声を使う通しテスト。先に swift build -c release を実行しておく。

実行: python3 scripts/live_test.py   (再生の試験は音量 0 で行うので、音は出ない)
"""
import array, http.client, json, math, os, signal, socket, subprocess, sys, tempfile, time, traceback, wave, io
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

BIN = Path(__file__).resolve().parent.parent / ".build/release/sirivoice"
LONG = "".join(f"これは{i}番目の文章です。" for i in range(1, 401))

class Server:
    def __init__(self, *extra):
        self.dir = tempfile.TemporaryDirectory()
        self.p = subprocess.Popen([BIN, "serve", "--port", "0", "--data-dir", self.dir.name, *extra], stdout=subprocess.PIPE, text=True)
        self.port = json.loads(self.p.stdout.readline())["port"]
    def __enter__(self): return self
    def __exit__(self, *_):
        if self.p.poll() is None: self.p.terminate()
        self.p.wait(10); self.p.stdout.close(); self.dir.cleanup()
    def call(self, method, path, body=None, headers=None):
        c = http.client.HTTPConnection("127.0.0.1", self.port, timeout=60)
        h = {"Content-Type": "application/json"} if body is not None else {}
        c.request(method, path, None if body is None else (body if isinstance(body, bytes) else json.dumps(body)), {**h, **(headers or {})})
        r = c.getresponse(); data = r.read(); c.close()
        return r.status, json.loads(data) if "json" in r.getheader("Content-Type", "") else data, r
    def synth(self, **body):
        status, data, r = self.call("POST", "/v1/synthesize", body)
        assert status == 200, (status, data)
        with wave.open(io.BytesIO(data)) as w:
            assert (w.getframerate(), w.getnchannels(), w.getsampwidth()) == (48000, 1, 2)
            return array.array("h", w.readframes(w.getnframes())), r

def rms(s): return math.sqrt(sum(x * x for x in s[::7]) / max(1, len(s[::7])))
def until(f, limit=10):
    end = time.time() + limit
    while time.time() < end:
        if f(): return True
        time.sleep(0.05)
    return False

def test_info():
    with Server() as s:
        _, st, _ = s.call("GET", "/v1/status")
        assert st["available"] and st["defaultVoice"] == "sakura" and st["playback"]["state"] == "idle", st
        _, v, _ = s.call("GET", "/v1/voices")
        assert [x["name"] for x in v["voices"] if x["isDefault"]] == ["Sakura"], v

def test_synthesis_and_settings():
    with Server() as s:
        text = "こんにちは。今日の天気は晴れです。"
        base, r = s.synth(text=text)
        assert "Sakura" in r.getheader("X-SiriVoice-Voice") and rms(base) > 500
        again, _ = s.synth(text=text)
        assert abs(len(again) - len(base)) < 2400
        half, _ = s.synth(text=text, settings={"volume": 0.5})
        assert 0.4 < rms(half) / rms(base) < 0.6
        mute, _ = s.synth(text=text, settings={"volume": 0})
        assert max(mute) == 0 == min(mute)
        fast, _ = s.synth(text=text, settings={"rate": 2})
        assert 0.45 < len(fast) / len(base) < 0.57, len(fast) / len(base)
        padded, _ = s.synth(text=text, settings={"preSilence": 1, "postSilence": 0.5})
        assert not any(padded[:48000]) and not any(padded[-24000:]) and abs(len(padded) - len(base) - 72000) < 2400
        high, _ = s.synth(text=text, settings={"pitch": 1.2})
        assert abs(len(high) - len(base)) < 2400
        _, r = s.synth(text=text, settings={"volume": 4})
        assert int(r.getheader("X-SiriVoice-Clipped-Samples")) > 0

def test_segments():
    with Server() as s:
        a, b = "今日は良い天気です。", "明日は雨です。"
        la, lb = len(s.synth(text=a)[0]), len(s.synth(text=b)[0])
        joined, _ = s.synth(segments=[{"text": a}, {"text": b}])
        assert abs(len(joined) - la - lb - 0.28 * 48000) < 4800, "文の間に自然な間が入る"
        tight, _ = s.synth(segments=[{"text": a, "settings": {"postSilence": 0}}, {"text": b}])
        assert abs(len(tight) - la - lb) < 4800, "無音 0 の指定を優先する"
        # 次の区間までの間隔。自然な間の代わりに入り、前後の無音とは足し合わせる。最後の区間のあとには入らない。
        def extra(first, second={}, **kw):
            pcm, _ = s.synth(segments=[{"text": a, "settings": first}, {"text": b, "settings": second}], **kw)
            return (len(pcm) - la - lb) / 48000
        for want, got in [(1.5, extra({"gapAfter": 1.5})), (0, extra({"gapAfter": 0})), (1.5, extra({"gapAfter": 1.5}, {"gapAfter": 3})),
                          (2.75, extra({"gapAfter": 1.5, "postSilence": 0.5}, {"preSilence": 0.75})), (0.28, extra({}, {"gapAfter": 3})),
                          (1, extra({}, settings={"gapAfter": 1})), (0.5, extra({"gapAfter": 0.5}, settings={"gapAfter": 1}))]:
            assert abs(got - want) < 0.1, (want, got)
        assert abs(len(s.synth(text=a, settings={"gapAfter": 2})[0]) - la) < 2400, "1 つだけなら入らない"
        mixed, _ = s.synth(segments=[{"text": "今日は"}, {"text": "とても", "settings": {"rate": 0.5, "volume": 2}}, {"text": "良い天気です。"}, {"text": "……"}])
        assert len(mixed) > 48000

def test_wait():
    with Server() as s:
        a, b = "今日は良い天気です。", "明日は雨です。"
        la, lb = len(s.synth(text=a)[0]), len(s.synth(text=b)[0])
        def extra(*parts, **kw): return (len(s.synth(segments=list(parts), **kw)[0]) - la - lb) / 48000
        A, B = {"text": a}, {"text": b}
        for want, got in [(2, extra(A, {"wait": 2}, B)), (3.5, extra(A, {"wait": 2}, {"wait": 1.5}, B)), (0, extra(A, {"wait": 0}, B)),
                          (2.75, extra({"text": a, "settings": {"postSilence": 0.5}}, {"wait": 2}, {"text": b, "settings": {"preSilence": 0.25}})),
                          (3, extra({"text": a, "settings": {"gapAfter": 1}}, {"wait": 2}, B)), (3, extra(A, {"wait": 2}, B, settings={"gapAfter": 1})),
                          (1 + 0.28 + 2, extra({"wait": 1}, A, B, {"wait": 2}))]:
            assert abs(got - want) < 0.1, (want, got)
        pcm, _ = s.synth(segments=[{"wait": 1}, A, {"wait": 2}])
        assert not any(pcm[:48000]) and not any(pcm[-96000:]), "前後の待ち時間は完全な無音"
        code, body = s.call("POST", "/v1/synthesize", {"segments": [{"wait": 1}]})[:2]
        assert code == 422 and body["error"]["code"] == "nothing_to_speak", (code, body)
        # 待っている間も、再生中の区間として数える。長く待つ途中でも、すぐ止められる。
        s.call("POST", "/v1/play", {"segments": [{"text": "短い。", "settings": {"volume": 0}}, {"wait": 600}, B]})
        def state(): return s.call("GET", "/v1/status")[1]["playback"]
        assert until(lambda: state().get("segment") == 1, 15), state()
        t = time.time(); s.call("POST", "/v1/stop"); assert state()["state"] == "stopped" and time.time() - t < 1

def test_ranges():
    with Server() as s:
        text = "今日はとても良い天気です。"
        plain, _ = s.synth(segments=[{"text": text}])
        louder, _ = s.synth(segments=[{"text": text, "ranges": [{"location": 3, "length": 3, "settings": {"volume": 0}}]}])
        silent = max((len(run) for run in "".join("0" if abs(x) == 0 else "1" for x in louder).split("1")), default=0)
        assert silent > 9600, "範囲の中だけ無音になる"
        paused, _ = s.synth(segments=[{"text": text, "settings": {"preSilence": 1}, "ranges": [{"location": 3, "length": 3, "settings": {"postSilence": 1}}]}])
        assert 1.6 * 48000 < len(paused) - len(plain) < 3.2 * 48000, "文の前の無音は先頭に 1 回だけ入る"
        assert s.call("POST", "/v1/synthesize", {"segments": [{"text": "短", "ranges": [{"location": 0, "length": 5, "settings": {}}]}]})[0] == 400

def test_progress():
    with Server() as s:
        parts = [{"text": f"{i}番目です。", "settings": {"volume": 0}} for i in range(1, 5)]
        s.call("POST", "/v1/play", {"segments": parts}); seen = []
        def poll():
            p = s.call("GET", "/v1/status")[1]["playback"]; seen.append(p.get("segment")); return p["state"] == "finished"
        assert until(poll, 15); order = [x for i, x in enumerate(seen) if x is not None and (i == 0 or seen[i - 1] != x)]
        assert order == [0, 1, 2, 3], order

def test_dictionary():
    with Server() as s:
        d = {"id": "names", "rules": [{"from": "nasne", "to": "ナスネ"}, {"from": "XG", "to": "エックスジー", "caseSensitive": True}]}
        assert s.call("POST", "/v1/dictionary", d)[0] == 200
        st, p, _ = s.call("POST", "/v1/dictionary/preview", {"text": "nasneとXGとxg"})
        assert st == 200 and p["converted"] == "ナスネとエックスジーとxg" and p["original"] == "nasneとXGとxg", p
        assert [w["original"] for w in p["words"] if w["source"] == "dictionary"] == ["nasne", "XG"], p
        assert s.call("POST", "/v1/dictionary/preview", {"text": "XG", "dictionaries": []})[1]["converted"] == "XG"
        f = Path(s.dir.name) / "dictionaries.json"
        f.write_text(f.read_text().replace("ナスネ", "なすね"))
        assert s.call("POST", "/v1/dictionary/preview", {"text": "nasne"})[1]["converted"] == "なすね", "手での編集が反映される"
        assert s.call("GET", "/v1/dictionary")[1]["dictionaries"][0]["id"] == "names"
        assert s.call("POST", "/v1/dictionary", {"id": "bad", "rules": [{"from": "(", "to": "", "match": "regex"}]})[0] == 400
        assert s.call("DELETE", "/v1/dictionary/names")[0] == 200 and s.call("DELETE", "/v1/dictionary/names")[0] == 404

def test_readings():
    """単語の一覧を取得し、1 語だけ読みを直して合成する。編集画面が行う操作と同じ流れ。"""
    with Server() as s:
        s.call("POST", "/v1/dictionary", {"id": "names", "rules": [{"from": "nasne", "to": "ナスネ"}]})
        text = "nasneをnasnebianにします。"
        words = s.call("POST", "/v1/dictionary/preview", {"text": text})[1]["words"]
        w = next(w for w in words if w["original"] == "nasnebian"); assert w["source"] == "none", w
        fix = {k: w[k] for k in ("location", "length", "original")} | {"reading": "ナスネビアン"}
        p = s.call("POST", "/v1/dictionary/preview", {"text": text, "readings": [fix]})[1]
        assert p["converted"] == "ナスネをナスネビアンにします。" and [x["source"] for x in p["words"]][:3] == ["dictionary", "none", "manual"], p
        fixed, _ = s.synth(segments=[{"text": text, "readings": [fix]}])
        same, _ = s.synth(text=p["converted"], dictionaries=[])
        assert abs(len(fixed) - len(same)) < 2400, "確認した読みどおりに合成される"
        for path in ("/v1/synthesize", "/v1/play"):
            status, body, _ = s.call("POST", path, {"segments": [{"text": "先頭に追加した" + text, "readings": [fix]}]})
            assert status == 400 and "ずれて" in body["error"]["message"], body

def test_errors_and_access():
    with Server() as s:
        ok = {"text": "a"}
        for want, args in [(404, ("GET", "/x")), (405, ("GET", "/v1/synthesize")), (400, ("POST", "/v1/synthesize", b"{")),
                           (400, ("POST", "/v1/synthesize", {"text": "a", "speed": 1})), (400, ("POST", "/v1/synthesize", {"text": "a", "settings": {"rate": 99}})),
                           (404, ("POST", "/v1/synthesize", {"text": "a", "voice": "Kyoko"})), (422, ("POST", "/v1/synthesize", {"text": "……"})),
                           (415, ("POST", "/v1/synthesize", ok, {"Content-Type": "text/plain"})), (409, ("POST", "/v1/pause")),
                           (403, ("GET", "/v1/status", None, {"Origin": "https://example.com"})), (403, ("GET", "/v1/status", None, {"Host": "example.com"}))]:
            status, body, _ = s.call(*args)
            assert status == want and body["error"]["message"], (args, status, body)
        listeners = subprocess.run(["lsof", "-nP", "-a", "-p", str(s.p.pid), "-iTCP", "-sTCP:LISTEN", "-Fn"], capture_output=True, text=True).stdout
        assert [l for l in listeners.splitlines() if l[0] == "n"] == [f"n127.0.0.1:{s.port}"], listeners
        r = subprocess.run([BIN, "serve", "--port", str(s.port)], capture_output=True, text=True)
        assert r.returncode == 1 and "使用中" in r.stderr

def test_cancel_and_streaming():
    with Server() as s:
        c = http.client.HTTPConnection("127.0.0.1", s.port, timeout=30); t = time.time()
        c.request("POST", "/v1/synthesize", json.dumps({"text": LONG, "format": "pcm"}), {"Content-Type": "application/json"})
        r = c.getresponse(); assert r.status == 200 and len(r.read(48000)) == 48000
        assert time.time() - t < 3, "全体の完成を待たずに届く"
        r.close(); c.close()
        active = lambda: len(s.call("GET", "/v1/status")[1]["syntheses"])
        assert until(lambda: active() == 0, 5), "PCM: 切断で中止される"
        c = http.client.HTTPConnection("127.0.0.1", s.port, timeout=30)
        c.request("POST", "/v1/synthesize", json.dumps({"text": LONG}), {"Content-Type": "application/json"})
        assert until(lambda: active() == 1, 5); c.close()
        assert until(lambda: active() == 0, 5), "WAV: 切断で中止される"
        assert len(s.synth(text="中止のあとも使えます。")[0]) > 48000

def test_playback():
    with Server() as s:
        play = lambda **k: s.call("POST", "/v1/play", {"settings": {"volume": 0}, **k})
        state = lambda: s.call("GET", "/v1/status")[1]["playback"]
        st, first, _ = play(text=LONG); assert st == 202 and first["state"] == "playing"
        assert until(lambda: state()["position"] > 0.5), state()
        assert s.call("POST", "/v1/pause")[1]["state"] == "paused"
        time.sleep(0.4); p = state()["position"]; time.sleep(0.8); assert state()["position"] - p < 0.05, "一時停止で進まない"
        assert s.call("POST", "/v1/resume")[1]["state"] == "playing"
        assert until(lambda: state()["position"] > p + 0.5), "再開で進む"
        second = play(text="短い文です。")[1]; assert second["id"] != first["id"]
        assert until(lambda: state()["state"] == "finished") and state()["id"] == second["id"] and state()["position"] > 0.8, state()
        play(text=LONG); assert s.call("POST", "/v1/stop")[1]["state"] == "stopped" and s.call("POST", "/v1/stop")[0] == 200
        assert play(text="a", voice="nobody")[0] == 404

def test_lifecycle():
    with Server("--idle-timeout", "2") as s:
        t = time.time(); assert s.call("POST", "/v1/play", {"text": "無操作でも再生が終わるまでは待ちます。これは終了時間を延ばすための文です。", "settings": {"volume": 0}})[0] == 202
        assert s.p.wait(20) == 0 and time.time() - t > 5, time.time() - t
    with Server() as s:
        c = http.client.HTTPConnection("127.0.0.1", s.port, timeout=30); c.request("POST", "/v1/synthesize", json.dumps({"text": LONG}), {"Content-Type": "application/json"})
        time.sleep(0.5); assert s.call("POST", "/v1/shutdown")[0] == 200 and s.p.wait(8) == 0; c.close()
    with Server() as s:
        s.p.send_signal(signal.SIGTERM); assert s.p.wait(5) == 0

def test_cli():
    with tempfile.TemporaryDirectory() as d:
        run = lambda *a, **k: subprocess.run([BIN, *a, "--data-dir", d], capture_output=True, **k)
        out = Path(d) / "a.wav"
        r = run("synth", "-o", out, "--json", input="標準入力から読みます。".encode()); assert r.returncode == 0 and json.loads(r.stdout)["duration"] > 1, r.stderr
        with wave.open(str(out)) as w: assert w.getnframes() > 48000
        assert len(run("synth", "-o", "-", "生のデータです。").stdout) > 48000
        (Path(d) / "r.json").write_text(json.dumps({"segments": [{"text": "一。"}, {"text": "二。", "settings": {"pitch": 1.2}}]}))
        assert run("synth", "--request", Path(d) / "r.json", "-o", out).returncode == 0
        assert run("dict", "set", "-", input=json.dumps({"id": "x", "rules": [{"from": "API", "to": "エーピーアイ"}]}).encode()).returncode == 0
        assert json.loads(run("dict", "preview", "APIです").stdout)["converted"] == "エーピーアイです"
        assert run("synth", "--bad").returncode == 2 and run("synth", "-o", "/nonexistent/a.wav", "あ").returncode == 1
        before = set(os.listdir(d)); p = subprocess.Popen([BIN, "synth", "-o", Path(d) / "long.wav", LONG], stderr=subprocess.PIPE)
        time.sleep(1); p.send_signal(signal.SIGINT); assert p.wait(5) == 130; p.stderr.close()
        assert set(os.listdir(d)) == before, "中止しても書きかけのファイルを残さない"

def main():
    tests = {k: v for k, v in globals().items() if k.startswith("test_") and (len(sys.argv) < 2 or sys.argv[1] in k)}
    def run(item):
        t = time.time()
        try: item[1](); return item[0], None, time.time() - t
        except Exception: return item[0], traceback.format_exc(limit=-2), time.time() - t
    failed = 0
    with ThreadPoolExecutor(4) as pool:
        for name, error, seconds in pool.map(run, tests.items()):
            print(f"{'失敗' if error else '成功'} {name} ({seconds:.1f}秒)"); failed += bool(error)
            if error: print(error)
    print(f"{len(tests) - failed}/{len(tests)} 件成功"); sys.exit(bool(failed))
main()
