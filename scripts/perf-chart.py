#!/usr/bin/env python3
"""Visuel des performances de Dynamic Island en arrière-plan (docs/performance*.svg).

Mesure (10 min, un relevé toutes les 2 s) :
    P=$(pgrep -x DynamicIsland)
    top -l 301 -s 2 -pid $P -stats pid,cpu,mem,power,idlew,threads \
      | awk -v p=$P '$1==p {print strftime("%s"), $2, $3, $4, $5, $6; fflush()}' > top.txt
Puis :
    python3 scripts/perf-chart.py top.txt "<contexte>" docs/ [spotify.txt]
spotify.txt (facultatif) : une ligne « <epoch> playing|paused » toutes les 10 s, relevée en même temps.
"""
import sys, statistics, html, re

src, context, out = sys.argv[1], sys.argv[2], sys.argv[3].rstrip("/")
states = [l.split()[1] if len(l.split()) > 1 else "" for l in open(sys.argv[4])] if len(sys.argv) > 4 else []
num = lambda x: float(re.sub(r"[^0-9.]", "", x) or 0)

def mem_mb(s):
    s = s.rstrip("+-")
    mult = {"K": 1 / 1024, "M": 1, "G": 1024}.get(s[-1], 1 / 1048576)
    return float(s[:-1] if s[-1] in "KMG" else s) * mult

rows = []
for line in open(src):
    p = line.split()
    if len(p) < 6:
        continue
    rows.append((int(p[0]), num(p[1]), mem_mb(p[2]), num(p[3]), num(p[4])))
rows = rows[1:]  # le premier relevé de top n'a pas de mesure CPU valable
t0 = rows[0][0]
t = [(r[0] - t0) / 60 for r in rows]
cpu = [r[1] for r in rows]
mem = [r[2] for r in rows]
power = [r[3] for r in rows]
wake = [r[4] for r in rows]
minutes = t[-1]

def pct(v, q):
    s = sorted(v)
    return s[min(len(s) - 1, int(round(q * (len(s) - 1))))]

def state_at(minute):
    if not states:
        return None
    return states[min(len(states) - 1, int(minute * 6))]

playing = [c for c, m in zip(cpu, t) if state_at(m) == "playing"]
paused = [c for c, m in zip(cpu, t) if state_at(m) == "paused"]
stats = []
if paused:
    stats.append(("CPU, music paused", f"{statistics.mean(paused):.1f} %", f"median {statistics.median(paused):.1f} % · average"))
if playing:
    stats.append(("CPU, music playing", f"{statistics.mean(playing):.1f} %", f"median {statistics.median(playing):.1f} % · average"))
if not states:
    stats.append(("CPU usage, average", f"{statistics.mean(cpu):.1f} %", f"median {statistics.median(cpu):.1f} % · 95th pct {pct(cpu, .95):.1f} %"))
stats += [
    ("Memory", f"{statistics.median(mem):.0f} MB", f"min {min(mem):.0f} · max {max(mem):.0f} MB"),
    ("Idle wake-ups", f"{statistics.mean(wake) / 2:.0f} /s", "average, per second"),
]

THEMES = {
    "light": dict(surface="#fcfcfb", tile="#f3f2ef", text1="#0b0b0b", text2="#52514e", muted="#8a8984",
                  grid="#e6e5e1", band="#efeeea", series="#2a78d6", area="#2a78d6", area_op=0.10, series2="#6250d6"),
    "dark": dict(surface="#1a1a19", tile="#242423", text1="#f0efec", text2="#c3c2b7", muted="#8f8e88",
                 grid="#33332f", band="#232322", series="#3987e5", area="#3987e5", area_op=0.16, series2="#9085e9"),
}

W, PAD = 1200, 48
FONT = "-apple-system, BlinkMacSystemFont, 'Segoe UI', Helvetica, Arial, sans-serif"

def nice_max(v, steps=(1, 2, 2.5, 5, 10)):
    import math
    if v <= 0:
        return 1
    e = 10 ** math.floor(math.log10(v))
    for s in steps:
        if s * e >= v:
            return s * e
    return 10 * e

def line_chart(c, x, y, w, h, xs, ys, ymax, ticks, unit, color, title, end_label, fill=True, ymin=0):
    o = []
    o.append(f'<text x="{x}" y="{y - 14}" font-size="15" font-weight="600" fill="{c["text1"]}">{html.escape(title)}</text>')
    sx = lambda v: x + v / minutes * w
    sy = lambda v: y + h - (v - ymin) / (ymax - ymin) * h
    for tv in ticks:
        yy = sy(tv)
        o.append(f'<line x1="{x}" x2="{x + w}" y1="{yy:.1f}" y2="{yy:.1f}" stroke="{c["grid"]}" stroke-width="1"/>')
        o.append(f'<text x="{x - 10}" y="{yy + 4:.1f}" font-size="12" text-anchor="end" fill="{c["muted"]}">{tv:g}{unit}</text>')
    for m in range(0, int(minutes) + 1, 2):
        o.append(f'<text x="{sx(m):.1f}" y="{y + h + 20}" font-size="12" text-anchor="middle" fill="{c["muted"]}">{m} min</text>')
    if fill and states:
        # bandes d'état (lecture / pause)
        runs, start = [], 0
        for i in range(1, len(states) + 1):
            if i == len(states) or states[i] != states[start]:
                runs.append((states[start], start / 6, min(minutes, i / 6))); start = i
        for st, a, b in runs:
            if st == "playing":
                o.append(f'<rect x="{sx(a):.1f}" y="{y}" width="{sx(b) - sx(a):.1f}" height="{h}" fill="{c["band"]}"/>')
            o.append(f'<text x="{(sx(a) + sx(b)) / 2:.1f}" y="{y + 18}" font-size="12" text-anchor="middle" fill="{c["text2"]}">{"Music playing" if st == "playing" else "Music paused"}</text>')
    pts = " ".join(f"{sx(a):.1f},{sy(b):.1f}" for a, b in zip(xs, ys))
    if fill:
        o.append(f'<polygon points="{sx(xs[0]):.1f},{sy(ymin):.1f} {pts} {sx(xs[-1]):.1f},{sy(ymin):.1f}" fill="{c["area"]}" fill-opacity="{c["area_op"]}"/>')
    o.append(f'<polyline points="{pts}" fill="none" stroke="{color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>')
    ex, ey = sx(xs[-1]), sy(ys[-1])
    o.append(f'<circle cx="{ex:.1f}" cy="{ey:.1f}" r="4" fill="{color}" stroke="{c["surface"]}" stroke-width="2"/>')
    o.append(f'<text x="{ex + 10:.1f}" y="{ey + 4:.1f}" font-size="12" fill="{c["text2"]}">{html.escape(end_label)}</text>')
    return o

def render(theme):
    c = THEMES[theme]
    H = 760
    o = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="{FONT}" role="img" '
         f'aria-label="Dynamic Island background performance: average CPU {stats[0][1]}, memory {stats[1][1]}">']
    o.append(f'<rect width="{W}" height="{H}" rx="16" fill="{c["surface"]}"/>')
    o.append(f'<text x="{PAD}" y="62" font-size="26" font-weight="700" fill="{c["text1"]}">Running in the background</text>')
    o.append(f'<text x="{PAD}" y="90" font-size="14" fill="{c["text2"]}">{html.escape(context)} · {minutes:.0f} minutes, one sample every 2 s</text>')
    # Chiffres clés
    nt = len(stats)
    tw, gap, ty = (W - 2 * PAD - (nt - 1) * 16) / nt, 16, 118
    for i, (label, value, detail) in enumerate(stats):
        tx = PAD + i * (tw + gap)
        o.append(f'<rect x="{tx:.1f}" y="{ty}" width="{tw:.1f}" height="112" rx="12" fill="{c["tile"]}"/>')
        o.append(f'<text x="{tx + 20:.1f}" y="{ty + 32}" font-size="13" fill="{c["text2"]}">{html.escape(label)}</text>')
        o.append(f'<text x="{tx + 20:.1f}" y="{ty + 72}" font-size="34" font-weight="700" fill="{c["text1"]}">{html.escape(value)}</text>')
        o.append(f'<text x="{tx + 20:.1f}" y="{ty + 96}" font-size="12" fill="{c["muted"]}">{html.escape(detail)}</text>')
    # CPU
    cx, cw = PAD + 50, W - 2 * PAD - 50 - 110
    import math
    step = nice_max(max(max(cpu), 2) * 1.05 / 4, (1, 2, 5, 10))
    cmax = math.ceil(max(max(cpu), 2) * 1.05 / step) * step
    cticks = [round(step * k, 6) for k in range(int(round(cmax / step)) + 1)]
    o += line_chart(c, cx, 300, cw, 210, t, cpu, cmax, cticks, " %", c["series"],
                    "CPU usage (% of one core)", f"{cpu[-1]:.1f} %")
    # Mémoire
    lo, hi = min(mem), max(mem)
    mmin = max(0, (int(lo) // 20) * 20 - 20)
    mmax = nice_max(hi - mmin + 10, (1, 2, 4, 5, 10)) + mmin
    mticks = [mmin + (mmax - mmin) * k / 2 for k in range(3)]
    o += line_chart(c, cx, 580, cw, 110, t, mem, mmax, mticks, " MB", c["series2"],
                    "Memory", f"{mem[-1]:.0f} MB", fill=False, ymin=mmin)
    o.append(f'<text x="{PAD}" y="{H - 22}" font-size="12" fill="{c["muted"]}">Measured with macOS top (CPU, memory footprint, idle wake-ups). 100 % = one full CPU core. Settings window closed.</text>')
    o.append("</svg>")
    return "\n".join(o)

open(f"{out}/performance.svg", "w").write(render("light"))
open(f"{out}/performance-dark.svg", "w").write(render("dark"))
for s in stats:
    print(s)
print(f"{len(rows)} relevés, {minutes:.1f} min")
