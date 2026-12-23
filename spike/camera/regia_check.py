import json, subprocess, sys, tempfile, time
from pathlib import Path
from autocut.video.probe import probe_video
from static_ffmpeg import run
from cutman.ingest.faststart import build_faststart_copy
from cutman.publish.cutter import cut_approved_clip
FFMPEG, FFPROBE = run.get_or_fetch_platform_executables_else_raise()
def show(p):
    o = subprocess.run([FFPROBE, "-v", "error", "-select_streams", "v", "-show_entries", "stream=codec_name,width,height,color_space,duration,r_frame_rate:stream_side_data=rotation", "-of", "json", str(p)], capture_output=True, text=True)
    s = json.loads(o.stdout)["streams"][0]; return {k: s.get(k) for k in ("codec_name","width","height","color_space","duration","r_frame_rate")} | {"rot": [d.get("rotation") for d in s.get("side_data_list", [])]}, o.stderr[:200]
src = Path(sys.argv[1])
with tempfile.TemporaryDirectory(dir=Path.home()/"dev") as t:
    t = Path(t); m = probe_video(src); print("probe", m)
    a = time.time(); c = build_faststart_copy(src, t/"copy.mp4"); print("player copy", round(time.time()-a,1), "s", show(c))
    end = float(show(src)[0]["duration"])
    for i,(x,y) in enumerate([(end/2, end/2+min(8,end/3)), (end-min(6,end/3), end-0.2)]):
        o = cut_approved_clip(c, t/f"clip{i}.mp4", start_sec=x, end_sec=y); print("clip", round(x,1), round(y,1), show(o))
        f = t/f"f{i}.png"; r = subprocess.run([FFMPEG, "-v", "error", "-y", "-ss", "1", "-i", str(o), "-frames:v", "1", str(f)], capture_output=True, text=True)
        d = subprocess.run([FFPROBE, "-v", "error", "-show_entries", "stream=width,height", "-of", "csv=p=0", str(f)], capture_output=True, text=True); print("  frame shown", d.stdout.strip(), r.stderr[:300])
        e = subprocess.run([FFMPEG, "-v", "error", "-i", str(o), "-t", "3", "-f", "null", "-"], capture_output=True, text=True); print("  decode errors:", e.stderr[:200] or "none")
