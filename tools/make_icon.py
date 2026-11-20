# Generates the Screen Audit icons (original artwork, MIT licensed with the repo).
# Requires: pip install cairosvg pillow
# Usage: python3 tools/make_icon.py  -> writes assets/*.png, *.svg, *.icns and assets/preview.png
import cairosvg, struct, io, os, shutil
from PIL import Image

def svg(variant="main"):
    badge = ""
    if variant == "camera":
        badge = '''<g transform="translate(300,730)"><circle r="120" fill="#11141a" stroke="#2c323d" stroke-width="10"/>
        <rect x="-62" y="-38" width="90" height="76" rx="14" fill="#e6e9ef"/><path d="M34,-22 L72,-44 L72,44 L34,22 Z" fill="#e6e9ef"/></g>'''
    elif variant == "nudge":
        badge = '''<g transform="translate(300,730)"><circle r="120" fill="#11141a" stroke="#2c323d" stroke-width="10"/>
        <rect x="-46" y="-55" width="30" height="110" rx="10" fill="#ffcc33"/><rect x="16" y="-55" width="30" height="110" rx="10" fill="#ffcc33"/></g>'''
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs>
  <linearGradient id="bg" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#2a2f3a"/><stop offset="1" stop-color="#0b0d12"/></linearGradient>
  <radialGradient id="glow" cx="0.5" cy="0.5" r="0.5"><stop offset="0" stop-color="#ff2a2a" stop-opacity="0.55"/><stop offset="1" stop-color="#ff2a2a" stop-opacity="0"/></radialGradient>
  <linearGradient id="body" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#f4f6fa"/><stop offset="1" stop-color="#b9c0cc"/></linearGradient>
  <linearGradient id="hood" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#ffffff"/><stop offset="1" stop-color="#d5dae3"/></linearGradient>
  <radialGradient id="lens" cx="0.42" cy="0.38" r="0.7"><stop offset="0" stop-color="#3a4150"/><stop offset="0.6" stop-color="#0d0f14"/><stop offset="1" stop-color="#000"/></radialGradient>
  <radialGradient id="iris" cx="0.5" cy="0.5" r="0.5"><stop offset="0" stop-color="#ff6a5a"/><stop offset="0.45" stop-color="#e0161b"/><stop offset="1" stop-color="#5a0004"/></radialGradient>
  <radialGradient id="rec" cx="0.4" cy="0.35" r="0.7"><stop offset="0" stop-color="#ff7b70"/><stop offset="1" stop-color="#d40d12"/></radialGradient>
  <filter id="sh" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="14" stdDeviation="16" flood-color="#000" flood-opacity="0.55"/></filter>
  <clipPath id="sq"><rect x="100" y="100" width="824" height="824" rx="185"/></clipPath>
</defs>
<rect x="100" y="100" width="824" height="824" rx="185" fill="url(#bg)"/>
<g clip-path="url(#sq)">
  <!-- faint scan lines for the surveillance-monitor feel -->
  <g stroke="#ffffff" stroke-opacity="0.035" stroke-width="4">
    {''.join(f'<line x1="100" y1="{y}" x2="924" y2="{y}"/>' for y in range(112, 924, 16))}
  </g>
  <circle cx="610" cy="560" r="300" fill="url(#glow)"/>
</g>
<!-- wall mount -->
<g filter="url(#sh)">
  <rect x="190" y="250" width="70" height="210" rx="18" fill="#8d95a3"/>
  <rect x="250" y="330" width="110" height="44" rx="14" fill="#a7aebb"/>
  <circle cx="360" cy="352" r="38" fill="#c4cad4"/>
</g>
<!-- camera body, tilted down toward the viewer -->
<g transform="rotate(24 520 420)" filter="url(#sh)">
  <rect x="330" y="330" width="420" height="190" rx="38" fill="url(#body)"/>
  <rect x="300" y="300" width="480" height="62" rx="28" fill="url(#hood)"/>
  <rect x="350" y="470" width="300" height="14" rx="7" fill="#9aa2b0" opacity="0.7"/>
  <!-- lens bezel -->
  <rect x="730" y="345" width="70" height="160" rx="26" fill="#1a1d24"/>
</g>
<!-- the eye: lens facing the viewer -->
<g filter="url(#sh)">
  <circle cx="640" cy="600" r="128" fill="#1a1d24"/>
  <circle cx="640" cy="600" r="104" fill="url(#lens)"/>
  <circle cx="640" cy="600" r="54" fill="url(#iris)"/>
  <circle cx="640" cy="600" r="20" fill="#120000"/>
  <circle cx="612" cy="570" r="16" fill="#ffffff" opacity="0.85"/>
</g>
<!-- REC dot -->
<circle cx="790" cy="236" r="66" fill="url(#glow)"/>
<circle cx="790" cy="236" r="38" fill="url(#rec)"/>
{badge}
</svg>'''

def render(s, size):
    return Image.open(io.BytesIO(cairosvg.svg2png(bytestring=s.encode(), output_width=size, output_height=size))).convert("RGBA")

ICNS = [("icp4",16),("icp5",32),("icp6",64),("ic07",128),("ic08",256),("ic09",512),("ic10",1024),("ic11",32),("ic12",64),("ic13",256),("ic14",512)]
def png_bytes(im):
    b = io.BytesIO(); im.save(b, "PNG", optimize=True); return b.getvalue()

def build(variant, name, out):
    s = svg(variant)
    open(f"{out}/{name}.svg","w").write(s)
    big = render(s, 1024); big.save(f"{out}/{name}.png")
    import tempfile; iconset = os.path.join(tempfile.mkdtemp(), f"{name}.iconset"); os.makedirs(iconset, exist_ok=True)
    for base in [16,32,128,256,512]:
        render(s, base).save(f"{iconset}/icon_{base}x{base}.png")
        render(s, base*2).save(f"{iconset}/icon_{base}x{base}@2x.png")
    chunks = b""
    for t, sz in ICNS:
        d = png_bytes(render(s, sz)); chunks += t.encode() + struct.pack(">I", len(d)+8) + d
    open(f"{out}/{name}.icns","wb").write(b"icns" + struct.pack(">I", len(chunks)+8) + chunks)

out = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "assets"); os.makedirs(out, exist_ok=True)
build("main","AppIcon",out); build("camera","CameraIcon",out); build("nudge","NudgeIcon",out)
# preview: 1024 main + small sizes + variants
prev = Image.new("RGBA",(1600,1100),(240,242,246,255))
prev.paste(render(svg("main"),1024),(0,0),render(svg("main"),1024))
y=20
for sz in [256,128,64,32,16]:
    im=render(svg("main"),sz); prev.paste(im,(1060,y),im); y+=sz+20
for i,v in enumerate(["camera","nudge"]):
    im=render(svg(v),256); prev.paste(im,(1330,20+i*280),im)
prev.save(os.path.join(out, "preview.png"))
