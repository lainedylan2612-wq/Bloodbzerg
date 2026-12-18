"""Rendu approché de l'onglet Bloodberg et de l'alerte : python tests/addon/draw.py [dossier] (défaut : dossier temporaire).
Positions réelles des éléments, polices approchées ; signale les textes qui débordent. Demande Pillow."""
import re
import sys
import tempfile

from client import Client

OUT = sys.argv[1] if len(sys.argv) > 1 else tempfile.mkdtemp(prefix="bzt-")
# objets simulés qui retiennent leur géométrie
GEO = r"""
ALL={}
local function geo(kind,parent,layer,font,sub)
  local o=newF0(); rawset(o,"G",{kind=kind,parent=parent,layer=layer,font=font,sub=sub,pts={},n=#ALL+1}); ALL[#ALL+1]=o
  rawset(o,"SetSize",function(s,w,h) s.G.w,s.G.h=w,h end) rawset(o,"SetWidth",function(s,w) s.G.w=w end) rawset(o,"SetHeight",function(s,h) s.G.h=h end)
  rawset(o,"SetPoint",function(s,p,a,b,c,d) local r
    if type(a)=="table" then r={p,a,b,c or 0,d or 0} elseif type(a)=="string" then r={p,s.G.parent,a,b or 0,c or 0} else r={p,s.G.parent,p,a or 0,b or 0} end
    s.G.pts[#s.G.pts+1]=r end)
  rawset(o,"ClearAllPoints",function(s) s.G.pts={} end) rawset(o,"SetAllPoints",function(s) s.G.pts={{"TOPLEFT",s.G.parent,"TOPLEFT",0,0},{"BOTTOMRIGHT",s.G.parent,"BOTTOMRIGHT",0,0}} end)
  rawset(o,"SetColorTexture",function(s,r,g,b,a) s.G.col={r,g,b,a or 1} end) rawset(o,"SetJustifyH",function(s,j) s.G.j=j end) rawset(o,"SetWordWrap",function(s,v) s.G.wrap=v end)
  rawset(o,"SetEnabled",function(s,v) s.G.off=not v end) rawset(o,"SetTexture",function(s,t) s.G.tex=t end)
  rawset(o,"CreateTexture",function(s,_,l,_,n) return geo("tex",s,l,nil,n) end) rawset(o,"CreateFontString",function(s,_,l,f) return geo("text",s,l,f) end)
  rawset(o,"CreateLine",function(s,_,l) local x=geo("line",s,l); rawset(x,"SetStartPoint",function(q,_,_,a,b) q.G.a={a,b} end) rawset(x,"SetEndPoint",function(q,_,_,a,b) q.G.b={a,b} end) rawset(x,"SetThickness",function(q,v) q.G.th=v end) return x end)
  return o
end
newF0=newF; GEO=geo; UIParent=geo("frame",nil); UIParent.G.w,UIParent.G.h=1400,900
CreateFrame=function(t,_,p,tpl) local f=geo(t=="EditBox" and "edit" or tpl=="UIPanelButtonTemplate" and "button" or "frame",p or UIParent); FRAMES[#FRAMES+1]=f return f end
AHF0=AuctionHouseFrame; AuctionHouseFrame=geo("frame",UIParent); AuctionHouseFrame.G.w,AuctionHouseFrame.G.h=800,538; AuctionHouseFrame:SetPoint("TOPLEFT",0,0)
AuctionHouseFrame.SetDisplayMode=AHF0.SetDisplayMode
"""
L = Client(before_addon=GEO).lua
L.execute(r"""
local B=BZNS.Bloodberg; PlaySound=function() return true end HOUR=23
local function fire(e,a) for _,f in ipairs(FRAMES) do if f._s and f._s.OnEvent then f._s.OnEvent(f,e,a) end end; local t=TIMERS; TIMERS={}; for _,x in ipairs(t) do x() end end
fire("AUCTION_HOUSE_SHOW"); B.frame:Show()
BAGS={{13444,40},{7080,12},{4306,200},{999999,3},{13468,8},{12820,30}}
for _,b in ipairs(BAGS) do BZNS.saved().flip[b[1]]={qty=b[2],cost=b[2]*100,log={}} end
B.scanBags(); B.buildSignals()
for _,b in ipairs(B.bags) do local e=H.items[b.id]; if e then B.live[b.id]={t=CLOCK,commodity=true,asks={{p=floor(e[6]*.97),q=40,mine=0},{p=floor(e[6]*.98),q=12,mine=b.id==7080 and 12 or 0},{p=e[6],q=300,mine=0},{p=floor(e[6]*1.04),q=1200,mine=0},{p=floor(e[6]*1.1),q=60,mine=0}}} else B.live[b.id]={t=CLOCK,asks={}} end end
for i,s in ipairs(B.signals) do if i%9~=0 then B.live[s.id]={t=CLOCK,commodity=true,asks={{p=floor(s.top*(i%5==0 and .85 or 1.2)),q=37,mine=0},{p=floor(s.top*1.5),q=800,mine=0}}} end end
VIEW=function(v,sel) B.setView(v); if sel then B.select(B.list[sel].id) end end
ALERT=function() B.frame.G.hide=true; B.checkAlert(); B.alertHold=0; B.renderAlert() end
""")
from PIL import Image, ImageDraw, ImageFont
F = lambda n: ImageFont.truetype('C:/Windows/Fonts/arial.ttf', n)
FONT = {'GameFontNormalLarge': (16, '#ffd100'), 'GameFontNormal': (12, '#ffd100'), 'GameFontHighlight': (12, '#fff'), 'GameFontNormalSmall': (10, '#ffd100'),
        'GameFontHighlightSmall': (10, '#fff'), 'GameFontDisableSmall': (10, '#808080'), 'GameFontDisable': (12, '#808080')}
P = {'TOPLEFT': (0, 0), 'TOP': (.5, 0), 'TOPRIGHT': (1, 0), 'LEFT': (0, .5), 'CENTER': (.5, .5), 'RIGHT': (1, .5), 'BOTTOMLEFT': (0, 1), 'BOTTOM': (.5, 1), 'BOTTOMRIGHT': (1, 1)}
ICON = re.compile(r'\|T.*?(Gold|Silver|Copper)Icon.*?\|t')


def runs(t, col):
    t = ICON.sub(lambda m: {'Gold': '\x01', 'Silver': '\x02', 'Copper': '\x03'}[m[1]], t)
    t = re.sub(r'\|T.*?\|t', '*', t)
    c, out = col, []
    for part in re.split(r'(\|c[0-9a-fA-F]{8}|\|r)', t):
        if part.startswith('|c'): c = '#' + part[4:]
        elif part == '|r': c = col
        elif part: out.append((part, c))
    return out


def width(t, f): return sum(8 if ch in '\x01\x02\x03' else f.getlength(ch) for ch in t)


def lines(o):
    g = o.G; size, col = FONT.get(g.font, (12, '#fff')); f = F(size); t = o._t or ''
    res = []
    for raw in str(t).split('\n'):
        cur, w = [], 0
        for part, c in runs(raw, col):
            for word in re.split(r'(?<= )', part):
                ww = width(word, f)
                if g.w and g.wrap is not False and cur and w + ww > g.w: res.append((cur, w)); cur, w = [], 0
                cur.append((word, c)); w += ww
        res.append((cur, w))
    return res, f, size


def rect(o, memo):
    k = o.G.n
    if k in memo: return memo[k]
    g = o.G; w, h = g.w, g.h
    if g.kind == 'text':
        ls, f, size = lines(o)
        w = w or max([x[1] for x in ls] + [0]); h = h or len(ls) * (size + 2)
    xs, ys = {}, {}
    for p in g.pts.values():
        r = rect(p[2], memo); a, b = P[p[1]], P[p[3]]
        xs[a[0]] = r[0] + b[0] * (r[2] - r[0]) + p[4]; ys[a[1]] = r[1] + b[1] * (r[3] - r[1]) - p[5]
    def span(d, size):
        if 0 in d and 1 in d: return d[0], d[1]
        if len(d) > 1 and 1 in d and not size: size = 0
        if not d: return 0, size or 0
        k = min(d) if 0 in d else max(d); return d[k] - k * (size or 0), d[k] + (1 - k) * (size or 0)
    x, y = span(xs, w), span(ys, h)
    memo[k] = (x[0], y[0], x[1], y[1]); return memo[k]


def visible(o):
    while o is not None:
        if o._v is False: return False
        o = o.G.parent
    return True


def inside(o, root):
    while o is not None:
        if o.G.n == root.G.n: return True
        o = o.G.parent
    return False


def shot(root, out, box):
    S = 1; img = Image.new('RGB', (box[2] - box[0], box[3] - box[1]), '#26221c'); d = ImageDraw.Draw(img, 'RGBA'); memo = {}
    L.globals().SEL = None
    order = {'BACKGROUND': 0, 'BORDER': 1, 'ARTWORK': 2, 'OVERLAY': 3}
    objs = [o for o in L.globals().ALL.values() if inside(o, root) and visible(o) and o.G.layer != 'HIGHLIGHT']
    depth = lambda o: 0 if o.G.parent is None else 1 + depth(o.G.parent)
    objs.sort(key=lambda o: ((depth(o.G.parent) if o.G.kind in ('tex', 'text') and o.G.parent is not None else depth(o)), order.get(o.G.layer, -1), o.G.sub or 0, o.G.n))
    over = []
    for o in objs:
        g = o.G
        if g.kind == 'line':
            p = rect(g.parent, memo); q = lambda v: (p[0] + v[1] - box[0], p[3] - v[2] - box[1])
            if g.a and g.b: d.line((*q(g.a), *q(g.b)), fill=tuple(int(255 * (g.col[i] or 0)) for i in (1, 2, 3, 4)), width=int(g.th or 1))
            continue
        r = rect(o, memo); x0, y0, x1, y1 = r[0] - box[0], r[1] - box[1], r[2] - box[0], r[3] - box[1]
        if g.kind == 'tex' and g.col: d.rectangle((x0, y0, x1, y1), fill=tuple(int(255 * (g.col[i] or 0)) for i in (1, 2, 3, 4)))
        elif g.kind == 'tex': d.rectangle((x0, y0, x1, y1), fill='#5b4a78')
        elif g.kind == 'frame' and g.n == root.G.n and root.G.parent.G.n == L.globals().UIParent.G.n: d.rectangle((x0, y0, x1 - 1, y1 - 1), fill='#0a0a0a', outline='#3ddc84')
        elif g.kind in ('button', 'edit'):
            d.rectangle((x0, y0, x1, y1), fill='#111' if g.kind == 'edit' else '#3a3a3a' if g.off else '#7a1a12', outline='#a08040')
            t = o._t or ''; f = F(12); rs = runs(str(t), '#fff' if g.kind == 'edit' else '#888' if g.off else '#ffd100'); w = sum(width(a, f) for a, _ in rs)
            if g.kind == 'button' and w > x1 - x0 - 8: over.append(('bouton', t))
            x = x0 + 4 if g.kind == 'edit' else (x0 + x1 - w) / 2
            for a, c in rs: d.text((x, (y0 + y1) / 2 - 7), a, font=f, fill=c); x += width(a, f)
        elif g.kind == 'text':
            ls, f, size = lines(o); y = y0
            for i, (ws, w) in enumerate(ls):
                if g.h and (i + 1) * (size + 2) > g.h + 2 or g.w and w > g.w + 2 or not g.w and g.wrap is False and w > x1 - x0 + 2: over.append((g.font, str(o._t)[:70], round(w), g.w or round(x1 - x0)))
                x = x1 - w if g.j == 'RIGHT' else (x0 + x1 - w) / 2 if g.j == 'CENTER' else x0
                for a, c in ws:
                    for ch in a:
                        if ch in '\x01\x02\x03': d.ellipse((x + 1, y + 2, x + 8, y + 9), fill={'\x01': '#e8b923', '\x02': '#c0c0c0', '\x03': '#b87333'}[ch]); x += 8
                        else: d.text((x, y), ch, font=f, fill=c); x += f.getlength(ch)
                y += size + 2
    img.save(out); print(out.split('/')[-1], 'débordements :', over or 'aucun')


g = L.globals(); B = g.BZNS.Bloodberg
g.VIEW('sell', 2); shot(B.frame, OUT + '/ui_sell.png', (0, 0, 800, 520))
g.VIEW('signals', 2); shot(B.frame, OUT + '/ui_sig.png', (0, 0, 800, 520))
L.execute('local B=BZNS.Bloodberg; local o=B.orders(); o[13444]={top=13000,qty=200,got=37,cost=37*12650,t=0}; o[13468]={top=4000,qty=100,got=0,cost=0,t=0}; o[7080]={top=25000,qty=20,got=20,cost=20*24000,t=0}; B.buildSignals(); B.openOrder(13444)'); shot(B.frame, OUT + '/ui_start.png', (0, 0, 800, 520))
g.ALERT(); shot(B.popup, OUT + '/ui_pop.png', (500, 130, 900, 340))
a = [Image.open(OUT + '/' + n) for n in ('ui_sell.png', 'ui_sig.png', 'ui_start.png', 'ui_pop.png')]
im = Image.new('RGB', (1610, 1050)); im.paste(a[0], (0, 0)); im.paste(a[1], (810, 0)); im.paste(a[2], (0, 530)); im.paste(a[3], (810, 530)); im.save(OUT + '/ui.png')
print(OUT)
