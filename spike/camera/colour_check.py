import subprocess, sys, tempfile
from pathlib import Path
import numpy as np
from static_ffmpeg import run
from cutman.publish.cutter import cut_approved_clip
from cutman.publish.reel_edit import render_reel
FF, FP = run.get_or_fetch_platform_executables_else_raise()
H = Path.home()/"dev"
def rgb(p, t, w, h):
    o = subprocess.run([FF,"-v","error","-ss",str(t),"-i",str(p),"-frames:v","1","-vf","scale=in_color_matrix=bt709:in_range=tv:out_range=pc:flags=accurate_rnd+full_chroma_int,format=rgb24","-f","rawvideo","-"],capture_output=True)
    if o.returncode: print(o.stderr[:300])
    return np.frombuffer(o.stdout,np.uint8).reshape(h,w,3).astype(int)
def grid(a, x0, y0, w, h):
    return np.array([a[int(y0+(r+.5)*h/4)-3:int(y0+(r+.5)*h/4)+3, int(x0+(c+.5)*w/6)-3:int(x0+(c+.5)*w/6)+3].mean((0,1)) for r in range(4) for c in range(6)])
def tags(p): return subprocess.run([FP,"-v","error","-select_streams","v","-show_entries","stream=codec_name,width,height,color_space,color_transfer,color_primaries,color_range","-of","csv=p=0",str(p)],capture_output=True,text=True).stdout.strip()
with tempfile.TemporaryDirectory(dir=H) as t:
    t = Path(t); src = H/"colours.mov"; ref = grid(rgb(src,1,1920,1080),0,0,1920,1080); print("file", tags(src))
    print("ref", ref[[0,3,5,8,14,20]].round(0).tolist())
    c = cut_approved_clip(src, t/"c.mp4", start_sec=0.5, end_sec=2.5); d = np.abs(grid(rgb(c,1,1920,1080),0,0,1920,1080)-ref); print("clip", tags(c), "max diff", d.max().round(1))
    r = render_reel([c],[None],[],t/"r.mp4"); fh = 1080*9/16; d = np.abs(grid(rgb(r,1,1080,1920),0,(1920-fh)/2,1080,fh)-ref); print("reel", tags(r), "max diff", d.max().round(1), "mean", d.mean().round(2))
