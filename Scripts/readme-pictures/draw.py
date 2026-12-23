#!/usr/bin/env python3
"""Draws the README's animated pictures.

Each frame is an SVG. Headless Chrome turns twelve of them at a time into one picture, which is
cut up and saved as an animated WebP with rounded, transparent corners.

    python3 draw.py <folder> [scene ...]

Scenes: queue, tiling, shortcuts, aiming, workspaces, groups. All of them take about a minute.
Needs macOS (for the system font), Google Chrome and Pillow 11.
"""
import math
import multiprocessing
import os
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ProcessPoolExecutor, ThreadPoolExecutor

from PIL import Image, ImageDraw, ImageFilter, ImageFont

CHROME = os.environ.get("CHROME", "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")

# Sizes are in the picture's own points (1200 x 800). Z is an icon on the strip, SX and PW are the
# strip's left edge and width, STEP is one place on it, HEAD the space the workspace number takes.
# LEAD is how many frames pass between a key going down and the desktop reacting.
(W, H) = (1200, 800)
LEAD = 4
FPS = 25
HEAD = 98
Z = 74
SX = 24
PW = Z + 24
STEP = Z + 14
MOD = '⌥⇧⌃'
NAME = {'code': 'Code', 'term': 'Terminal', 'mail': 'Mail', 'chat': 'Chat', 'web': 'Browser', 'music': 'Music', 'sim': 'Simulator', 'set': 'Settings'}
WALL = {'queue': '#9fb8e6', 'groups': '#b7abe2', 'aiming': '#e9bda6', 'tiling': '#9ccabf', 'shortcuts': '#e5b3c2'}

# What a window shows is one symbol in its icon's color. Background, symbol.
TONE = {'code': ('#272150', '#9d90f2'), 'term': ('#15323a', '#7fc4bd'), 'mail': ('#ebf3fe', '#6aa5f3'), 'chat': ('#eaf7ef', '#5fc489'), 'web': ('#fdf1e8', '#ee9f70'), 'music': ('#fdecf1', '#ec7f9d'), 'sim': ('#d5f0f0', '#3fb2be')}

# The middle of each icon's gradient, for lines cut out of a filled symbol.
MID = {'code': '#736bea', 'term': '#1c3f46', 'mail': '#4597f5', 'chat': '#48be76', 'web': '#f59f50', 'music': '#ee7190', 'sim': '#3fb9c5', 'set': '#8790a3'}

# Symbols on a 24 x 24 grid.
SYMBOL = {'code': '<path d="M8 6 2.5 12 8 18M16 6l5.500 6L16 18M13.500 4.500l-3 15"/>', 'term': '<path d="M4 6l6 6-6 6M12 18h8"/>', 'mail': '<rect x="2.500" y="5" width="19" height="14" rx="2"/><path d="M3 7l9 7 9-7"/>', 'chat': '<path d="M12 4c5.500 0 9.500 3.300 9.500 7.500S17.500 19 12 19c-1.200 0-2.400-.2-3.400-.5L4 20.500l1.200-3.700C3.500 15.400 2.500 13.500 2.500 11.500 2.500 7.300 6.500 4 12 4z"/>', 'web': '<circle cx="12" cy="12" r="9.500"/><path d="M2.500 12h19M12 2.500c6 6 6 13 0 19M12 2.500c-6 6-6 13 0 19"/>', 'music': '<path d="M9 18V5l11-2v13"/><ellipse cx="6" cy="18" rx="3" ry="2.500"/><ellipse cx="17" cy="16" rx="3" ry="2.500"/>', 'lock': '<rect x="5" y="11" width="14" height="10" rx="2"/><path d="M8 11V7.500a4 4 0 0 1 8 0V11"/>', 'sim': '<rect x="6.500" y="2.500" width="11" height="19" rx="3"/><path d="M10.700 18.300h2.600"/>', 'door': '<path d="M13 4H5.500v16H13M10 12h10.500M16.500 8l4 4-4 4"/>', 'set': '<circle cx="12" cy="12" r="3.400"/><path d="M12 5.600V2.600" transform="rotate(0 12 12)"/><path d="M12 5.600V2.600" transform="rotate(45 12 12)"/><path d="M12 5.600V2.600" transform="rotate(90 12 12)"/><path d="M12 5.600V2.600" transform="rotate(135 12 12)"/><path d="M12 5.600V2.600" transform="rotate(180 12 12)"/><path d="M12 5.600V2.600" transform="rotate(225 12 12)"/><path d="M12 5.600V2.600" transform="rotate(270 12 12)"/><path d="M12 5.600V2.600" transform="rotate(315 12 12)"/><circle cx="12" cy="12" r="6.600"/>'}

# The workspace number in the rounded system font, as outlines, so the browser need not have it.
NUM = {'1': 'M39.17 52.78Q38.06 52.78 37.36 52.07Q36.66 51.36 36.66 50.20L36.66 28.67L36.55 28.67L31.92 31.90Q31.21 32.39 30.47 32.39Q29.68 32.39 29.15 31.86Q28.62 31.33 28.62 30.49Q28.62 29.88 28.89 29.41Q29.16 28.93 29.81 28.49L35.65 24.38Q36.62 23.71 37.31 23.51Q38.00 23.30 38.80 23.30Q40.17 23.30 40.93 24.07Q41.69 24.84 41.69 26.17L41.69 50.20Q41.69 51.36 40.99 52.07Q40.29 52.78 39.17 52.78Z', '2': 'M29.31 52.38Q28.12 52.38 27.50 51.78Q26.88 51.18 26.88 50.22Q26.88 49.47 27.19 48.92Q27.49 48.38 28.31 47.60L37.08 38.92Q38.90 37.09 39.90 35.89Q40.89 34.68 41.27 33.72Q41.64 32.75 41.64 31.66Q41.64 30.37 41.04 29.37Q40.43 28.37 39.37 27.80Q38.30 27.23 36.92 27.23Q35.62 27.23 34.59 27.67Q33.55 28.10 32.79 28.97Q32.02 29.84 31.51 31.15Q31.13 31.91 30.62 32.31Q30.11 32.71 29.23 32.71Q28.17 32.71 27.59 32.12Q27.00 31.53 27.00 30.58Q27.00 30.02 27.16 29.50Q27.55 27.95 28.80 26.49Q30.04 25.02 32.11 24.07Q34.17 23.13 36.96 23.13Q39.83 23.13 42.02 24.17Q44.20 25.22 45.43 27.07Q46.66 28.92 46.66 31.34Q46.66 33.02 46.06 34.47Q45.45 35.93 44.07 37.60Q42.68 39.28 40.29 41.61L33.72 48.09L33.72 48.19L45.16 48.19Q46.18 48.19 46.77 48.76Q47.36 49.34 47.36 50.29Q47.36 51.22 46.77 51.80Q46.18 52.38 45.16 52.38Z', '3': 'M36.70 52.96Q34.19 52.96 32.26 52.33Q30.34 51.69 29.00 50.58Q27.67 49.47 26.91 48.03Q26.38 47.03 26.38 46.00Q26.38 44.99 27.00 44.39Q27.61 43.79 28.67 43.79Q30.13 43.79 30.89 45.30Q31.39 46.39 32.16 47.16Q32.93 47.94 34.06 48.35Q35.19 48.77 36.77 48.77Q38.39 48.77 39.62 48.19Q40.85 47.61 41.54 46.60Q42.23 45.58 42.23 44.29Q42.24 41.99 40.67 40.75Q39.10 39.52 36.34 39.52L34.72 39.52Q33.76 39.52 33.22 39.00Q32.68 38.47 32.68 37.61Q32.68 36.76 33.22 36.23Q33.76 35.70 34.72 35.70L36.23 35.70Q37.81 35.70 39.00 35.15Q40.18 34.59 40.84 33.61Q41.50 32.63 41.50 31.36Q41.50 30.10 40.96 29.17Q40.42 28.23 39.35 27.71Q38.28 27.19 36.68 27.19Q35.33 27.19 34.33 27.56Q33.33 27.94 32.63 28.68Q31.94 29.43 31.45 30.55Q31.05 31.49 30.54 31.87Q30.04 32.25 29.14 32.25Q28.07 32.25 27.52 31.67Q26.96 31.08 26.96 30.11Q26.96 29.56 27.08 29.07Q27.20 28.57 27.46 28.05Q28.14 26.63 29.41 25.52Q30.68 24.40 32.51 23.76Q34.33 23.13 36.66 23.13Q39.65 23.13 41.83 24.09Q44.01 25.04 45.21 26.74Q46.42 28.44 46.42 30.65Q46.42 32.46 45.63 33.84Q44.84 35.22 43.49 36.12Q42.14 37.02 40.40 37.38L40.40 37.48Q43.58 37.77 45.51 39.59Q47.43 41.41 47.43 44.40Q47.43 46.96 46.05 48.89Q44.67 50.81 42.26 51.89Q39.85 52.96 36.70 52.96Z'}

# Gradients and filters. cs1 and cs2 are the window shadows, lks the keycap one, q... the icons.
DEFS = '<filter id="lks" x="-30%" y="-30%" width="160%" height="170%"><feDropShadow dx="0" dy="5" stdDeviation="7" flood-color="#1a2450" flood-opacity="0.22"/></filter><linearGradient id="lrim" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".95"/><stop offset=".45" stop-color="#fff" stop-opacity=".3"/><stop offset="1" stop-color="#fff" stop-opacity=".8"/></linearGradient><filter id="lbl" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="16"/></filter><filter id="cs1" x="-30%" y="-30%" width="160%" height="170%"><feDropShadow dx="0" dy="8" stdDeviation="12" flood-color="#18224a" flood-opacity="0.2"/></filter><filter id="cs2" x="-30%" y="-30%" width="160%" height="170%"><feDropShadow dx="0" dy="18" stdDeviation="22" flood-color="#18224a" flood-opacity="0.38"/></filter><linearGradient id="qcode" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#8b84f5"/><stop offset="1" stop-color="#5d54dc"/></linearGradient><linearGradient id="qterm" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#2f6066"/><stop offset="1" stop-color="#10252b"/></linearGradient><linearGradient id="qmail" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#62b1fb"/><stop offset="1" stop-color="#2f7ff0"/></linearGradient><linearGradient id="qchat" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#62d08c"/><stop offset="1" stop-color="#2fae62"/></linearGradient><linearGradient id="qweb" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fbb765"/><stop offset="1" stop-color="#f08a3c"/></linearGradient><linearGradient id="qmusic" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#f78ba5"/><stop offset="1" stop-color="#e4567a"/></linearGradient><linearGradient id="qsim" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#5fd3d6"/><stop offset="1" stop-color="#1f9fb4"/></linearGradient><linearGradient id="gloss" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#fff" stop-opacity=".55"/><stop offset=".5" stop-color="#fff" stop-opacity=".06"/><stop offset="1" stop-color="#fff" stop-opacity=".2"/></linearGradient><linearGradient id="qset" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#a3abbd"/><stop offset="1" stop-color="#6b7489"/></linearGradient><pattern id="hs" width="9" height="9" patternUnits="userSpaceOnUse" patternTransform="rotate(45)"><path d="M0 0V9" stroke="#0a7aff" stroke-opacity=".4" stroke-width="2"/></pattern>'

# ---- Drawing helpers


def ic(n, x, y, look, c, sw=2, extra=''):
    return f'<g transform="translate({x},{y}) scale({look / 24})" fill="none" stroke="{c}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round" {extra}>{SYMBOL[n]}</g>'


def r(x, y, w, h, f, rx=0, extra=''):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{f}" {extra}/>'


def t(x, y, look, txt, c, font='Helvetica Neue', w=500, a='start', extra=''):
    return f'<text x="{x}" y="{y}" font-size="{look}" fill="{c}" font-family="{font}" font-weight="{w}" text-anchor="{a}" {extra}>{txt}</text>'


def al(v, body):
    return body if v > 0.985 else '' if v < 0.02 else f'<g opacity="{v:.2f}">{body}</g>'


def sym(a, x, y, z, c, bg, sw=2):
    """A symbol. Mail, Chat and Music are filled, as in the system's own symbols."""
    if a == 'mail':
        b = f'<rect x="1.800" y="4.400" width="20.400" height="15.200" rx="3.400" fill="{c}" stroke="none"/><path d="M3.400 7.200l7.200 5.900a2.200 2.200 0 0 0 2.800 0l7.200-5.900" stroke="{bg}" stroke-width="1.700"/>'
    elif a == 'chat':
        b = SYMBOL['chat'].replace('/>', f' fill="{c}"/>')
    elif a == 'music':
        b = SYMBOL['music'].replace('<ellipse', f'<ellipse fill="{c}"')
    else:
        b = SYMBOL[a]
    return f'<g transform="translate({x:.1f},{y:.1f}) scale({z / 24:.4f})" fill="none" stroke="{c}" stroke-width="{sw}" stroke-linecap="round" stroke-linejoin="round">{b}</g>'

# ---- The look


class Look:
    focus = '#0a7aff'
    ink = '#1f2636'
    font = 'system-ui'
    rad = 26
    dimc = '#100c2c'
    dimo = 0.52
    sc = 'queue'
    cam = 1
    uid = ''
    nr = False
    under = []
    cfg = dict(dt=0, rec=0)

    def back(self):
        self.under = []
        return self.paint()

    def paint(self, b=''):
        if self.sc != 'workspaces':
            return f'<image href="wallpapers/{self.sc}0{b}.png" width="1242" height="802"/>'
        return ''.join((f'<image href="wallpapers/{k}1{b}.png" width="1242" height="802" x="{round((i + 1 - self.cam) * 1240, 1)}"/>' for (i, k) in enumerate(['groups', 'aiming', 'tiling']) if abs(i + 1 - self.cam) < 1))

    def glass(self, x, y, w, h, rx, white, f):
        i = f'k{self.uid}{round(x)}_{round(y * 10)}_{round(w)}'
        hit = [u for u in self.under if u[0] < x + w + 40 and u[0] + u[2] > x - 40 and (u[1] < y + h + 40) and (u[1] + u[3] > y - 40)]
        o = f'<g filter="url(#{f})">' + r(x, y, w, h, '#b3c0ea', rx) + f'''</g><clipPath id="{i}">{r(x, y, w, h, '#000', rx)}</clipPath><g clip-path="url(#{i})">''' + self.paint('b')
        if hit:
            o += '<g filter="url(#lbl)">' + ''.join((r(*u, '#eef2fb', 18) for u in hit)).replace('fill="#eef2fb"', 'fill="#eef2fb" fill-opacity=".38"') + '</g>'
        return o + r(x, y, w, h, '#fff', 0, f'fill-opacity="{white}"') + '</g>' + r(x + 1, y + 1, w - 2, h - 2, 'none', rx - 1, 'stroke="url(#lrim)" stroke-width="2"')

    def panel(self, x, y, w, h, main=True):
        return self.glass(x, y, w, h, 30, 0.42, 'cs1')

    def mark(self, x, y, w, h, k):
        return r(x, y, w, h, '#fff', 23) if k == 'aim' else r(x, y, w, h, self.focus, 23) + r(x + 3.5, y + 3.5, w - 7, h - 7, '#fff', 19.5)

    def lock(self, x, y):
        return f'<circle cx="{x - 4}" cy="{y + 8}" r="19" fill="{self.focus}" stroke="#fff" stroke-width="3"/>' + ic('lock', x - 15, y - 3, 22, '#fff', 2.6)

    def cap(self, x, y, w, k):
        return self.glass(x, y, w, 62, 20, 0.62, 'lks') + t(x + w / 2, y + (50 if k == '⌃' else 42), 30, k, self.ink, 'system-ui', 500, 'middle')

    def icon(self, a, x, y, z):
        x += 1
        y += 1
        z -= 2
        h = z / 2
        k = z * 0.035
        e = z - k
        f = lambda v: f'{v:.1f}'
        p = f'M0 {f(h)}C0 {f(k)} {f(k)} 0 {f(h)} 0S{f(z)} {f(k)} {f(z)} {f(h)} {f(e)} {f(z)} {f(h)} {f(z)} 0 {f(e)} 0 {f(h)}Z'
        return f'<g transform="translate({x:.1f},{y:.1f})"><path d="{p}" fill="url(#q{a})"/><path d="{p}" fill="none" stroke="url(#gloss)" stroke-width="{z * 0.03:.1f}"/></g>' + sym(a, x + z * 0.2, y + z * 0.2, z * 0.6, '#fff', MID[a], 1.9)

    def chrome(self, a, x, y, w, h, fo):
        d = a in ('code', 'term')
        bg = TONE[a][0] if a in TONE else '#f6f7fa'
        i = f'c{self.uid}{a}'
        dc = ('#ff5f57', '#febc2e', '#28c840') if fo else ('#ffffff33' if d else '#00000022',) * 3
        tc = ('#fff' if d else '#1d1d1f') if fo else '#ffffff80' if d else '#1d1d1f73'
        o = f"""<g transform="translate({x},{y})"><g filter="url(#{('cs2' if fo else 'cs1')})">""" + r(0, 0, w, h, bg, self.rad) + f'''</g><clipPath id="{i}">{r(0, 0, w, h, '#000', self.rad)}</clipPath><g clip-path="url(#{i})">''' + ''.join((f'<circle cx="{29 + j * 25}" cy="29" r="8" fill="{c}"/>' for (j, c) in enumerate(dc))) + t(108, 36, 20, NAME[a], tc, self.font, 700)
        if a == 'set':
            o += f'<g transform="translate(0,40)">' + settings(w, h - 40, self.cfg) + '</g>'
        else:
            z = min(150, w * 0.34, (h - 60) * 0.5)
            o += sym(a, round(w / 2 - z / 2, 1), round(h / 2 + 12 - z / 2, 1), round(z, 1), TONE[a][1], bg, 1.7)
        o += '</g>' + r(0.75, 0.75, w - 1.5, h - 1.5, 'none', self.rad - 0.75, f'''stroke="{('#fff' if d else '#000')}" stroke-opacity="{(0.16 if d else 0.1)}" stroke-width="1.5"''')
        return o + (self.ring(w, h, self.rad) if fo and (not self.nr) else '') + '</g>'

    def phone(self, x, y, w, h, fo):
        (bg, mark) = TONE['sim']
        k = w / 319
        R_ = round(58 * k)
        b = round(11 * k, 1)
        z = w * 0.42
        o = f"""<g transform="translate({x},{y})"><g filter="url(#{('cs2' if fo else 'cs1')})">""" + r(0, 0, w, h, '#15161f', R_) + '</g>'
        o += r(0, 0, w, h, '#15161f', R_) + r(b, b, round(w - 2 * b, 1), round(h - 2 * b, 1), bg, round(R_ - b, 1)) + r(round(w / 2 - 42 * k, 1), round(b + 14 * k, 1), round(84 * k, 1), round(24 * k, 1), '#15161f', round(12 * k, 1))
        return o + sym('sim', w / 2 - z / 2, h / 2 - z / 2, z, mark, bg, 1.7) + (self.ring(w, h, R_) if fo and (not self.nr) else '') + '</g>'

    def ring(self, w, h, rad):
        return r(-5.5, -5.5, w + 11, h + 11, 'none', rad + 5.5, 'stroke="#fff" stroke-width="3" stroke-opacity=".9"') + r(-2, -2, w + 4, h + 4, 'none', rad + 2, f'stroke="{self.focus}" stroke-width="5"')

    def win(self, a, x, y, w, h, fo):
        self.under = self.under + [(x, y, w, h)] if a == 'sim' else self.under
        return self.phone(x, y, w, h, fo) if a == 'sim' else self.chrome(a, x, y, w, h, fo)

    def outline(self, a, x, y, w, h):
        return r(round(x - 3, 1), round(y - 3, 1), round(w + 6, 1), round(h + 6, 1), 'none', (round(58 * w / 319) if a == 'sim' else self.rad) + 3, 'stroke="#fff" stroke-width="6"')

    def dim(self):
        return r(0, 0, W, H, self.dimc, 0, f'fill-opacity="{self.dimo}"')
look = Look()

# ---- Menu bar, the Settings window and the launcher
SF = ImageFont.truetype('/System/Library/Fonts/SFNS.ttf', 18)


def menubar(E):
    n = next((NAME[v['app']] for (k, v) in E.items() if k.startswith('w:') and v['fo']), 'Finder')
    n = 'WindowQueue' if n == 'Settings' else n
    c = '#1d1d1f'
    o = r(0, 0, W, 36, '#fff', 0, 'fill-opacity=".28"') + t(30, 25, 18, n, c, 'system-ui', 700)
    x = 30 + SF.getlength(n) * 1.07 + 26
    for m in ('File', 'Edit', 'View', 'Window'):
        o += t(round(x), 25, 18, m, c, 'system-ui', 500)
        x += SF.getlength(m) * 1.02 + 26
    o += t(1170, 25, 18, '9:41', c, 'system-ui', 500, 'end') + f'<g fill="none" stroke="{c}" stroke-width="2"><rect x="1078" y="12" width="26" height="13" rx="4"/><path d="M1107.500 16.500v4" stroke-linecap="round"/></g>' + r(1081, 15, 17, 7, c, 2)
    return al(1, o)


def settings(w, h, c):
    (x, y, W2, R) = (28, 20, w - 56, 73)
    o = t(x + 4, y + 20, 22, 'Shortcuts', '#1f2636', 'system-ui', 700) + r(x, y + 40, W2, R * 4, '#fff', 18, 'stroke="#e3e7ef" stroke-width="1.5"')
    rows = [('Double tap ⌥', ['Nothing extra', 'Open the launcher'][c['dt']], 0), ('New terminal', ['Unset', 'Press keys…', '⌥↩'][c['rec']], c['rec'] == 1), ('Search windows', '⌥Space', 0), ('Next window', '⌥]', 0)]
    for (i, (a, b, on)) in enumerate(rows):
        Y = y + 40 + i * R
        pw = 236 if i == 0 else 164
        X = x + W2 - 18 - pw
        if i:
            o += r(x + 20, Y, W2 - 40, 1.5, '#e1e6f0')
        o += t(x + 22, Y + 46, 22, a, '#1f2636', 'system-ui', 500) + r(X, Y + 14, pw, 45, '#e4ecff' if on else '#fff', 12, f'''stroke="{('#0a7aff' if on else '#d5dbe7')}" stroke-width="{(2.5 if on else 1.5)}"''')
        o += t(X + (18 if i == 0 else pw / 2), Y + 45, 20, b, '#0a7aff' if on else '#8a94aa' if b in ('Unset', 'Nothing extra') else '#1f2636', 'system-ui', 500, 'start' if i == 0 else 'middle')
        if i == 0:
            o += f'<path d="M{X + pw - 28} {Y + 33}l6-6 6 6M{X + pw - 28} {Y + 43}l6 6 6-6" fill="none" stroke="#8a94aa" stroke-width="2.5" stroke-linecap="round" stroke-linejoin="round"/>'
    return o


def picker(x, y, w, v):
    X = x + w - 28 - 18 - 236 - 14
    Y = y + 40 + 22 + 40 + 8
    o = '<g filter="url(#cs2)">' + r(X, Y, 264, 8 + 4 * 50 + 8, '#fbfcff', 18) + '</g>'
    for (i, n) in enumerate(['Nothing extra', 'Open the launcher', 'Search windows', 'Show Mission Control']):
        if i == v['hot']:
            o += r(X + 8, Y + 8 + i * 50, 248, 50, '#0a7aff', 12)
        o += t(X + 26, Y + 40 + i * 50, 20, n, '#fff' if i == v['hot'] else '#1f2636', 'system-ui', 500)
    return al(v['al'], o)


def launcher(v):
    (x, y, w, R) = (361, 66, 600, v['rows'])
    o = '<g filter="url(#cs2)">' + r(x, y, w, 84 + 66 * len(R) + 10, '#211d33', 26) + r(x + 1, y + 1, w - 2, 84 + 66 * len(R) + 8, 'none', 25, 'stroke="#fff" stroke-opacity=".18" stroke-width="2"') + '</g>'
    o += (t(x + 30, y + 51, 26, v['q'], '#fff', 'system-ui', 500) if v['q'] else t(x + 30, y + 51, 26, 'Search for apps and commands…', '#9a94b5', 'system-ui', 400)) + r(x, y + 80, w, 1.5, '#fff', 0, 'fill-opacity=".12"')
    for (i, a) in enumerate(R):
        Y = y + 88 + i * 66
        if i == 0:
            o += r(x + 10, Y, w - 20, 62, '#fff', 16, 'fill-opacity=".12"')
        o += look.icon(a, x + 22, Y + 8, 46) + t(x + 84, Y + 39, 22, NAME[a], '#fff', 'system-ui', 600) + t(x + w - 32, Y + 39, 19, 'App', '#9a94b5', 'system-ui', 500, 'end')
    return al(v['al'], o)

# ---- What is on the screen. A scene is a list of states, each a step from the one before.


class State:

    def __init__(self, order, focus, **k):
        self.order = list(order)
        self.focus = focus
        self.z = [a for a in reversed(order) if a != focus] + [focus]
        self.groups = []
        self.lock = False
        self.aim = []
        self.pos = {}
        self.space = {a: 1 for a in order}
        self.cur = 1
        self.menu = 0
        self.tiled = False
        self.keys = []
        self.dur = 1
        self.__dict__.update(k)

    def step(self, dur, keys, **k):
        n = State.__new__(State)
        n.__dict__ = {q: v.copy() if hasattr(v, 'copy') else v for (q, v) in self.__dict__.items()}
        n.dur = dur
        n.keys = keys
        n.__dict__.update(k)
        if 'focus' in k and k['focus']:
            top = [a for a in n.order if n.tiled and a in n.tl and (a != k['focus'])] if n.tiled and k['focus'] in n.tl else []
            n.z = [a for a in n.z if a != k['focus'] and a not in top] + top + [k['focus']]
        return n

    def entries(self):
        o = []
        for a in self.order:
            g = next((g for g in self.groups if a in g), None)
            if g is None:
                o.append((a,))
            elif tuple(g) not in o:
                o.append(tuple(g))
        return o


def elems(st):
    """Everything on the screen in a state, by name, with its place. The names pair things up between states."""
    E = {}
    en = [e for e in st.entries() if not getattr(st, 'here', 0) or st.space[e[0]] == st.cur]
    fg = next((tuple(g) for g in st.groups if st.focus in g), None)
    dr = 1 if fg and (not st.lock) else 0
    slot = st.focus is None
    H1 = HEAD + (len(en) + slot) * STEP
    H0 = (len(fg) + 2 * dr) * STEP + 10 if fg else 0
    y = (H - H1 - (H0 + 16 if H0 else 0)) / 2 + 20
    if fg:
        g = '-'.join(fg)
        E['gp:' + g] = dict(y=y, h=H0, al=1)
        at = lambda i: y + 12 + i * STEP
        if dr:
            E[f'dr:{g}:0'] = dict(y=at(0), al=1, lit=1.0 * (st.focus == fg[0]))
            E[f'dr:{g}:1'] = dict(y=at(len(fg) + 1), al=1, lit=1.0 * (st.focus == fg[-1]))
        for (i, a) in enumerate(fg):
            E[f'gi:{g}:{a}'] = dict(x=SX + 12, y=at(i + dr), s=Z, al=1, app=a, foc=a == st.focus)
        E['gs:' + g] = dict(y=at(fg.index(st.focus) + dr) - 5, al=1)
        if st.lock:
            E['lk:' + g] = dict(y=y + 4, al=1)
        y += H0 + 16
    E['mp'] = dict(y=y, h=H1, al=1, f=0.7 if fg else 1)
    E['ws'] = dict(y=y + 31, n=st.cur, c=st.cur, al=1)
    row = lambda i: y + HEAD + i * STEP
    for (i, e) in enumerate(en):
        Y = row(i)
        for (j, a) in enumerate(e):
            E['i:' + a] = dict(x=SX + 12 + (j * Z * 0.35 if len(e) > 1 else 0), y=Y + 2 + (j * Z * 0.35 if len(e) > 1 else 0), s=Z * 0.65 if len(e) > 1 else Z, al=1, app=a, foc=a == st.focus, lift=getattr(st, 'lift', None) == a)
        for a in e:
            v = E['i:' + a]
            if v['lift']:
                v['s'] = Z * 1.14
                v['x'] -= Z * 0.07
                v['y'] -= Z * 0.07
        if st.aim and all((a in st.aim for a in e)):
            E['am:' + e[0]] = dict(y=Y - 3, al=1, ho='i:' + e[0])
        if st.focus in e and (not st.aim or (len(st.aim) == 1 and st.aim[0] != st.focus)):
            E['sel'] = dict(y=Y - 3, al=1, ho='i:' + e[0])
    if slot:
        E['sl'] = dict(y=row(len(en)) + 2, al=1)
    for a in st.order:
        (x, yy, w, h) = st.pos[a]
        (yy, h) = (round(50 + (yy - 24) * 0.961), round(h * 0.961))
        E['w:' + a] = dict(x=x, y=yy, w=w, h=h, off=st.space[a] - st.cur, ord=st.z.index(a), al=1, app=a, fo=a == st.focus, rg=a == st.focus and (not st.aim), am=1.0 * (a in st.aim), mk=1.0 * (a in st.aim), pop=0, sc=1)
    if st.aim:
        E['dim'] = dict(al=1)
    if st.menu:
        E['menu'] = dict(y=min(560, y + HEAD - 3), al=1, st=st.menu, n=len(st.aim))
    for (k, v) in getattr(st, 'extra', {}).items():
        E[k] = dict(v)
    return E

# ---- Movement between two states


def ease(t):
    return 1 - (1 - t) ** 3 * (1 - 0.0 * t)


def spring(t):
    return 1 + 2.1 * (t - 1) ** 3 + 1.1 * (t - 1) ** 2
clamp = lambda v: max(0, min(1, v))
io = lambda t: t * t * (3 - 2 * t)


def tween(A, B, t):
    """The screen `t` seconds after the change from A to B."""
    fold = 'dim' in A and any((k.startswith('gp:') and k not in A for k in B))
    left = any((k.startswith('gp:') and k not in B for k in A))
    unf = 'find' in A and 'find' not in B
    al_ = lambda K: {k[3:] for k in K if k.startswith('gp:')}
    u = lambda d, T: clamp((t - d) / T)
    closed = [k for k in ('w:mail', 'w:web', 'w:music') if k in A and k not in B]
    D = 0.32 if closed else 0
    ng = al_(B) - al_(A)
    mv = 0.1 if unf or ('menu' in A and 'menu' not in B) else 0
    o = {}
    sw = A['ws']['n'] != B['ws']['n']
    SP = 0.3 if sw else 0.46
    pm = ease(u(0.2, 0.4)) if fold else spring(u(0.1 if left else D, SP))
    pr = ease(u(0, 0.3)) if fold else spring(u(D, SP))
    my = A['mp']['y'] + (B['mp']['y'] - A['mp']['y']) * pm
    mix = lambda a, b, p, ks: {k: a[k] + (b[k] - a[k]) * p for k in ks}
    for k in {**A, **B}:
        (a, b) = (A.get(k), B.get(k))
        P = k.split(':')[0]
        if a and b:
            v = dict(b)
            if P == 'w':
                v.update(mix(a, b, ease(u(mv, 0.42)), 'xywh'))
                v['off'] = a['off'] + (b['off'] - a['off']) * ease(u(0, 0.24))
                v['am'] = a['am'] + (b['am'] - a['am']) * ease(u(0, 0.14 if b['am'] < a['am'] else 0.24))
                v['mk'] = a['mk'] if 'dim' in A and 'dim' not in B else v['am']
                if b['fo'] and (not a['fo']):
                    v['pop'] = math.sin(math.pi * u(mv, 0.34))
                if unf and t < 0.1:
                    (v['ord'], v['fo'], v['rg']) = (a['ord'], a['fo'], a['rg'])
                if closed:
                    v['ord'] = a['ord']
            elif k == 'ws':
                v['c'] = a['c'] + (b['c'] - a['c']) * ease(u(0, 0.24))
                v['y'] = my + 31
            else:
                p = pr if P in ('i', 'mp') else io(u(0, 0.6)) if P == 'ptr' else spring(u(D, 0.46))
                v.update(mix(a, b, p, [q for q in ('x', 'y', 'h', 's', 'lit') if q in b]))
                v['al'] = 1
                if P == 'mp':
                    v['y'] = my
                    v['f'] = a['f'] + (b['f'] - a['f']) * ease(u(0.36 if fold else 0.1, 0.2))
                if P == 'i':
                    (ra, rb) = (a['y'] - A['mp']['y'], b['y'] - B['mp']['y'])
                    v['y'] = my + ra + (rb - ra) * pr
                if P == 'i' and b['foc'] and (abs(ra - rb) > 60) and (b['s'] > 60) and (abs(a['s'] - b['s']) < 1):
                    z = 0.07 * math.sin(math.pi * u(D, 0.4)) * b['s']
                    v['s'] += z
                    v['x'] -= z / 2
                    v['y'] -= z / 2
                    v['bz'] = z / 2
        elif b:
            g = k.split(':')[1] if ':' in k else ''
            d = (0.44 if fold else 0.24) if g in ng and P in ('gp', 'gi', 'gs', 'dr', 'lk') else 0.18 if P == 'dr' else D + 0.22 if k == 'sel' and D else 0.12 if k == 'sl' else 0
            q = io(u(0, 0.24)) if k == 'dim' else ease(u(d, 0.14 if P == 'dr' and g not in ng else 0.2))
            v = {**b, 'al': q}
            if sw and P in ('i', 'sl'):
                v['y'] += my - B['mp']['y']
            elif P == 'w' and (not sw):
                v['sc'] = 0.9 + 0.1 * q
            elif P == 'i' and (not sw) and (g not in ng):
                z = b['s'] * 0.4 * (1 - q)
                v['s'] -= z
                v['x'] += z / 2
                v['y'] += z / 2 + my - B['mp']['y']
            if P in ('gp', 'gi', 'gs', 'dr', 'lk') and g in ng:
                v['y'] += 14 * (1 - q)
        else:
            j = next((i for (i, c) in enumerate(closed) if c[2:] == k.split(':')[-1]), None)
            if j is not None:
                q = io(u(0.08 * j, 0.17))
                v = {**a, 'al': 1 - q}
                if P == 'w':
                    v['sc'] = 1 - 0.09 * q
                if P == 'i':
                    z = a['s'] * 0.4 * q
                    v['s'] -= z
                    v['x'] += z / 2
                    v['y'] += z / 2
            else:
                v = {**a, 'al': 1 - u(0, 0.22 if k == 'dim' else 0.1)}
                if sw and P in ('i', 'sl'):
                    v['y'] += my - A['mp']['y']
        if v.get('al', 1) > 0.01:
            o[k] = v
    hy = lambda h, d: o[h]['y'] + o[h].get('bz', 0) - 5 if h in o else d
    for (k, v) in o.items():
        if k == 'sel' or k[:3] == 'am:':
            (a, b) = (A.get(k), B.get(k))
            if a and b:
                (ya, yb) = (hy(a['ho'], a['y']), hy(b['ho'], b['y']))
                v['y'] = ya + (yb - ya) * (spring(u(0.1, 0.46)) if unf else pr)
            elif not closed or b:
                v['y'] = hy(v['ho'], v['y'])
    if sw:
        for (k, v) in o.items():
            if k == 'sel' or k[:2] == 'i:':
                v['al'] *= clamp(1 - (v['y'] + Z - o['mp']['y'] - o['mp']['h']) / 16)
    return o

# ---- One frame
LAYOUTS3 = [('Main and stack', [(0, 0, 0.6, 1), (0.6, 0, 0.4, 0.5), (0.6, 0.5, 0.4, 0.5)]), ('Columns', [(0, 0, 0.33, 1), (0.33, 0, 0.33, 1), (0.66, 0, 0.34, 1)]), ('Rows', [(0, 0, 1, 0.33), (0, 0.33, 1, 0.33), (0, 0.66, 1, 0.34)])]
LAYOUTS = {2: [('Side by side', [(0, 0, 0.5, 1), (0.5, 0, 0.5, 1)]), ('Stacked', [(0, 0, 1, 0.5), (0, 0.5, 1, 0.5)])], 3: LAYOUTS3}


def menu(e):
    R = LAYOUTS[e['n']]
    x = SX + PW + 14
    y = e['y']
    o = look.panel(x, y, 268, 8 + 58 * len(R) + 4)
    for (i, (n, fr)) in enumerate(R):
        yy = y + 8 + i * 58
        hot = i == 0 and e['st'] == 2
        if i == 0:
            o += r(x + 8, yy, 252, 54, look.focus if hot else '#1f2636', 22, '' if hot else 'fill-opacity=".13"')
        c = '#fff' if hot else '#1f2636'
        for (a, b, w, h) in fr:
            o += r(round(x + 24 + a * 46, 1), round(yy + 11 + b * 32, 1), round(w * 46 - 4, 1), round(h * 32 - 4, 1), c, 2.5)
        o += t(x + 86, yy + 35, 22, n, c, look.font, 600)
    return al(e['al'], o)


def strip(E):
    """The strip, the group's own strip above it, and what floats over the desktop."""
    o = ''
    part = lambda p: [(k, v) for (k, v) in E.items() if k.startswith(p)]
    icn = lambda v: al(v['al'], look.icon(v['app'], round(v['x'], 1), round(v['y'], 1), round(v['s'], 1)))
    dash = lambda y, c, fill: r(SX + 15, round(y + 3, 1), Z - 6, Z - 6, fill, 16, f'stroke="{c}" stroke-width="2.5" stroke-dasharray="7 6"')
    for (k, v) in part('gp:'):
        o += al(v['al'], look.panel(SX, round(v['y'], 1), PW, round(v['h'], 1), False))
    for (k, v) in part('dr:'):
        c = '#0a7aff' if v['lit'] > 0.5 else '#5b6680'
        o += al(v['al'], dash(v['y'], c, '#0a7aff22' if v['lit'] > 0.5 else 'none') + ic('door', SX + 12 + Z / 2 - 14, round(v['y'] + Z / 2 - 14, 1), 28, c, 2))
    for (k, v) in part('gs:'):
        o += al(v['al'], look.mark(SX + 7, round(v['y'], 1), PW - 14, Z + 10, 'sel'))
    for (k, v) in part('gi:'):
        o += icn(v)
    for (k, v) in part('lk:'):
        o += al(v['al'], look.lock(SX + PW - 4, v['y']))
    m = E['mp']
    q = look.panel(SX, round(m['y'], 1), PW, round(m['h'], 1)) + f"""<g transform="translate({SX + 12},{round(m['y'] + 12, 1)})">""" + r(0, 0, Z, Z, '#fff', 20, 'fill-opacity=".55"') + f'''<path d="{NUM[str(E['ws']['n'])]}" fill="#000" fill-opacity=".85"/></g>'''
    if 'sl' in E:
        q += al(E['sl']['al'], dash(E['sl']['y'], '#0a7aff', 'url(#hs)'))
    carry = [k for (k, v) in part('i:') if v.get('bz') or (v['foc'] and v['lift'])]
    I_ = part('i:')
    for (k, v) in part('am:'):
        q += al(v['al'], look.mark(SX + 7, round(v['y'], 1), PW - 14, Z + 10, 'aim'))
    sl = al(E['sel']['al'], look.mark(SX + 7, round(E['sel']['y'], 1), PW - 14, Z + 10, 'sel')) if 'sel' in E else ''
    if not carry:
        q += sl
    q += ''.join((icn(v) for (k, v) in sorted(I_, key=lambda kv: kv[1]['foc']) if k not in carry and (not v['lift'])))
    if carry:
        q += sl + ''.join((icn(v) for (k, v) in I_ if k in carry and (not v['lift'])))
    q += ''.join(('<g filter="url(#cs1)">' + icn(v) + '</g>' for (k, v) in I_ if v['lift']))
    o += al(m['f'], q)
    if 'pick' in E and 'w:set' in E:
        w_ = E['w:set']
        o += picker(w_['x'], w_['y'], w_['w'], E['pick'])
    if 'lch' in E:
        o += launcher(E['lch'])
    if 'ptr' in E:
        p = E['ptr']
        o += f"""<g transform="translate({p['x']:.1f},{p['y']:.1f}) scale(1.5)" filter="url(#lks)"><path d="M0 0V22.500L5.600 17.400 9.400 26 13.400 24.300 9.700 15.900H17Z" fill="#111" stroke="#fff" stroke-width="1.800" stroke-linejoin="round"/></g>"""
    if 'menu' in E:
        o += menu(E['menu'])
    return o


def keys(K):
    if not K or K[1] < 0.02:
        return ''
    (ks, a, down) = K
    ws = [136 if k == 'Space' else 68 for k in ks]
    x = 661 - (sum(ws) + 10 * len(ks) - 10) / 2
    o = ''
    for (i, k) in enumerate(ks):
        d = down[i]
        w = ws[i]
        X = x + sum(ws[:i]) + 10 * i
        o += f'<g transform="translate(0,{round(5 * d, 1)})">' + look.cap(X, 712, w, k) + (r(X, 712, w, 62, look.focus, 20, f'fill-opacity="{round(0.12 * d, 2)}"') + r(X + 1.25, 713.25, w - 2.5, 59.5, 'none', 19, f'stroke="{look.focus}" stroke-width="2.5" stroke-opacity="{round(d, 2)}"') if d > 0.02 else '') + '</g>'
    return al(a, o)


def hidden(R, C):
    """Whether the rectangle R is fully covered by the rectangles C, so it need not be drawn."""
    (x, y, w, h) = R
    C = [c for c in C if c[0] < x + w and c[0] + c[2] > x and (c[1] < y + h) and (c[1] + c[3] > y)]
    if not C:
        return False
    X = sorted({x, x + w, *[min(max(v, x), x + w) for c in C for v in (c[0], c[0] + c[2])]})
    Y = sorted({y, y + h, *[min(max(v, y), y + h) for c in C for v in (c[1], c[1] + c[3])]})
    return all((any((c[0] <= (a + b) / 2 <= c[0] + c[2] and c[1] <= (p + q) / 2 <= c[1] + c[3] for c in C)) for (a, b) in zip(X, X[1:]) for (p, q) in zip(Y, Y[1:])))


def frame(E, K):
    look.cam = E['ws']['c']
    look.cfg = E.get('cfg', look.cfg)
    o = look.back()
    if 'bare' in E:
        return o
    o += menubar(E)
    ws = sorted([v for (k, v) in E.items() if k.startswith('w:')], key=lambda v: v['ord'])
    vis = []
    f1 = lambda v: round(v, 1)
    box = [(v['x'] + v['off'] * 1240, v['y'], v['w'], v['h'], v['al']) for v in ws]
    for (n, v) in enumerate(ws):
        x = box[n][0]
        if x > W + 30 or x + v['w'] < -30 or hidden(box[n][:4], [c for c in box[n + 1:] if c[4] >= 1]):
            continue
        look.nr = not v['rg']
        k = v['sc'] * (1 + 0.03 * v['pop'])
        (cx, cy) = (x + v['w'] / 2, v['y'] + v['h'] / 2)
        T = '' if abs(k - 1) < 0.001 else f'translate({cx:.1f},{cy:.1f}) scale({k:.4f}) translate({-cx:.1f},{-cy:.1f})'
        o += al(v['al'], f'<g transform="{T}">' + look.win(v['app'], f1(x), f1(v['y']), f1(v['w']), f1(v['h']), v['fo']) + '</g>')
        vis.append((v, x, T))
    if 'dim' in E:
        rr = lambda v, x, T, c: f'<g transform="{T}">' + r(f1(x), f1(v['y']), f1(v['w']), f1(v['h']), c, round(58 * v['w'] / 319) if v['app'] == 'sim' else look.rad) + '</g>'
        m = ''.join((al(v['al'], rr(v, x, T, '#fff') + (al(v['mk'], rr(v, x, T, '#4a4a4a')) if v['mk'] > 0.02 else '')) for (v, x, T) in vis)) if any((v['mk'] > 0.02 for (v, _, _) in vis)) else ''
        o += f'''<mask id="dm{look.uid}" maskUnits="userSpaceOnUse" x="0" y="0" width="{W}" height="{H}">{r(0, 0, W, H, '#fff')}{m}</mask>''' + al(E['dim']['al'], f'<g mask="url(#dm{look.uid})">{look.dim()}</g>')
    for (n, (v, x, T)) in enumerate(vis):
        if v['am'] <= 0.02:
            continue
        e = (1 - v['am']) * 14
        b = (x - e, v['y'] - e, v['w'] + 2 * e, v['h'] + 2 * e)
        wl = look.outline(v['app'], *b)
        g = f'<g transform="{T}">' + wl.replace('stroke="#fff" stroke-width="6"', 'stroke="#100c2c" stroke-opacity=".35" stroke-width="10"') + wl + '</g>'
        top = [c for c in vis[n + 1:] if c[1] < x + v['w'] + 6 and c[1] + c[0]['w'] > x - 6 and (c[0]['y'] < v['y'] + v['h'] + 6) and (c[0]['y'] + c[0]['h'] > v['y'] - 6)]
        if top:
            i = f'ol{look.uid}{n}'
            hid = ''.join((r(f1(c[1]), f1(c[0]['y']), f1(c[0]['w']), f1(c[0]['h']), '#737373', look.rad) for c in top))
            g = f'''<mask id="{i}" maskUnits="userSpaceOnUse" x="0" y="0" width="{W}" height="{H}">{r(0, 0, W, H, '#fff')}{hid}</mask><g mask="url(#{i})">{g}</g>'''
        o += al(v['am'] * v['al'], g)
    return o + strip(E) + keys(K)


def frames(L):
    """The screen and the held keys for each frame of a scene."""
    out = []
    prev = None
    for (n, st) in enumerate(L):
        B = elems(st)
        nx = L[n + 1].keys if n + 1 < len(L) else None
        pk = L[n - 1].keys if n else None
        N = round((st.dur + (0.1 if st.keys else 0) + (0.1 if n == len(L) - 1 else 0)) * FPS)
        same = nx == st.keys and nx
        hold = pk == st.keys
        for i in range(N):
            tt = i / FPS
            te = (i - ((1 if prev and prev['ws']['n'] != B['ws']['n'] else 7 if st.keys == ['⌥', '⌥'] else LEAD) if st.keys else 0) + 1) / FPS
            E = B if prev is None or te > 1.0 else prev if te <= 0 else tween(prev, B, te)
            K = None
            if st.keys:
                end = N / FPS if same else min(N / FPS - 0.08, 1.15)
                a = 1 if tt < end - 0.12 else clamp((end - tt) / 0.12)
                if not hold:
                    a = min(a, clamp((tt + 0.04) / 0.08))
                pr = clamp(1 - (tt - 0.14) / 0.12) if tt > 0.14 else 1
                mods = [k in MOD and len(st.keys) > 1 for k in st.keys]
                down = [(0.75 if tt < end - 0.2 or same else 0.75 * clamp((end - 0.08 - tt) / 0.12)) if m else pr for m in mods]
                down = [clamp(1 - (tt - 0.1) / 0.08), clamp((tt - 0.18) / 0.06) * clamp(1 - (tt - 0.34) / 0.1)] if st.keys == ['⌥', '⌥'] else down
                K = (st.keys, round(a, 2), [round(d, 2) for d in down])
            out.append((E, K))
        prev = B
    return out

# ---- The scenes. Window places are written for a screen without a menu bar, `elems` fits them under it.


def scenes():
    o = {}
    Q = lambda L: lambda d, k, **q: L.append(L[-1].step(d, k, **q))
    L = [State(['web', 'music', 'chat', 'code'], 'web', dur=0.7, pos={'web': (146, 24, 600, 420), 'music': (770, 24, 406, 420), 'chat': (770, 268, 406, 420), 'code': (206, 288, 540, 400)})]
    A = Q(L)
    for f in ('music', 'chat', 'code'):
        A(0.85, ['⌥', ']'], focus=f)
    L[-1].dur = 1.05
    for od in (['web', 'music', 'code', 'chat'], ['web', 'code', 'music', 'chat'], ['code', 'web', 'music', 'chat']):
        A(0.75, ['⌥', '⇧', '['], order=od)
    L[-1].dur = 1.6
    o['queue'] = L
    L = [State(['term', 'code', 'mail', 'chat', 'web'], 'mail', dur=0.6, groups=[('term', 'code')], pos={'term': (146, 24, 526, 330), 'code': (196, 268, 572, 420), 'mail': (696, 24, 480, 376), 'chat': (756, 268, 420, 420), 'web': (616, 268, 560, 420)})]
    A = Q(L)
    A(0.65, ['⌥'], aim=['mail'])
    A(0.85, ['⇧', ']'], aim=['mail', 'chat'])
    A(1.5, ['G'], aim=[], groups=[('term', 'code'), ('mail', 'chat')], focus='mail')
    A(1.0, ['⌃', '⌥', 'L'], lock=True)
    for f in ('chat', 'mail', 'chat'):
        A(0.75, ['⌥', ']'], focus=f)
    A(1.0, ['⌃', '⌥', 'L'], lock=False)
    A(1.7, ['⌥', ']'], focus='web')
    o['groups'] = L
    L = [State(['chat', 'mail', 'web', 'music', 'term', 'code'], 'chat', dur=0.6, pos={'chat': (146, 248, 400, 440), 'term': (186, 24, 460, 320), 'web': (626, 24, 550, 344), 'mail': (716, 320, 460, 368), 'music': (500, 300, 360, 388), 'code': (670, 168, 506, 520)})]
    A = Q(L)
    A(0.65, ['⌥'], aim=['chat'])
    A(0.65, [']'], aim=['mail'])
    A(0.6, ['⇧', ']'], aim=['mail', 'web'])
    A(0.95, ['⇧', ']'], aim=['mail', 'web', 'music'])
    A(2.3, ['Q'], aim=[], order=['chat', 'term', 'code'], z=['code', 'term', 'chat'], focus='chat')
    o['aiming'] = L
    (T1, T2, T3) = ((146, 24, 319, 664), (489, 24, 687, 320), (489, 368, 687, 320))
    L = [State(['sim', 'code', 'term'], 'sim', dur=0.6, pos={'sim': (500, 56, 288, 600), 'code': (146, 24, 560, 420), 'term': (676, 308, 500, 380)})]
    A = Q(L)
    A(0.6, ['⌥'], aim=['sim'])
    A(0.65, ['⇧', ']'], aim=['sim', 'code'], menu=1)
    A(0.75, ['⇧', ']'], aim=['sim', 'code', 'term'], menu=1)
    A(0.8, ['→'], menu=2)
    A(1.4, ['↩'], aim=[], menu=0, tiled=True, tl=['sim', 'code', 'term'], pos={'sim': T1, 'code': T2, 'term': T3}, focus='sim')
    A(0.9, ['⌥', ']'], focus='code')
    A(1.15, ['⌥', '⇧', ']'], order=['sim', 'term', 'code'], pos={'sim': T1, 'term': T2, 'code': T3})
    A(1.8, ['⌥', '⇧', '['], order=['sim', 'code', 'term'], pos={'sim': T1, 'code': T2, 'term': T3})
    o['tiling'] = L
    sp = {'music': 1, 'web': 1, 'code': 2, 'chat': 2}
    L = [State(['web', 'music', 'code', 'chat'], 'music', dur=0.6, here=1, space=sp, pos={'music': (146, 208, 440, 480), 'web': (456, 24, 720, 520), 'code': (446, 24, 640, 492), 'chat': (736, 268, 440, 420)})]
    A = Q(L)
    A(0.8, ['⌥', '2'], cur=2, focus='code')
    A(0.8, ['⌥', '1'], cur=1, focus='music')
    A(1.3, ['⌥', '⇧', '2'], cur=2, space={**sp, 'music': 2}, order=['web', 'code', 'chat', 'music'], focus='music')
    A(1.0, ['⌥', '0'], cur=3, focus=None)
    A(0.8, ['⌥', '2'], cur=2, focus='music')
    A(1.2, ['⌥', '⇧', '1'], cur=1, space=sp, order=['web', 'music', 'code', 'chat'], focus='music')
    o['workspaces'] = L
    P = lambda x, y: dict(x=x, y=y, al=1)
    C = lambda dt, rec: dict(dt=dt, rec=rec, al=1)
    L = [State(['web', 'set', 'chat'], 'set', dur=0.5, extra={'cfg': C(0, 0), 'ptr': P(560, 640)}, pos={'web': (146, 24, 640, 400), 'chat': (776, 24, 400, 484), 'set': (206, 254, 660, 434), 'term': (636, 432, 540, 256), 'music': (836, 24, 340, 392)})]
    A = Q(L)
    A(0.5, [], extra={'cfg': C(0, 0), 'ptr': P(796, 410)})
    A(0.35, [], extra={'cfg': C(0, 0), 'ptr': P(796, 410), 'pick': dict(al=1, hot=0)})
    A(0.6, [], extra={'cfg': C(0, 0), 'ptr': P(796, 466), 'pick': dict(al=1, hot=1)})
    A(0.45, [], extra={'cfg': C(1, 0), 'ptr': P(796, 466)})
    A(0.65, [], extra={'cfg': C(1, 1), 'ptr': P(802, 492)})
    A(1.0, ['⌥', '↩'], extra={'cfg': C(1, 2), 'ptr': P(802, 492)})
    X = lambda q, *R: {'cfg': C(1, 2), 'lch': dict(q=q, rows=list(R), al=1)}
    s1 = {k: 1 for k in ('web', 'set', 'chat', 'music', 'term')}
    A(1.1, ['⌥', '⌥'], extra=X('', 'web', 'music', 'mail'))
    A(0.3, ['M'], extra=X('m', 'music', 'mail'))
    A(0.65, ['U'], extra=X('mu', 'music'))
    A(1.4, ['↩'], extra={'cfg': C(1, 2)}, order=['web', 'set', 'music', 'chat'], space=s1, z=['chat', 'web', 'set', 'music'], focus='music')
    A(1.9, ['⌥', '↩'], order=['web', 'set', 'music', 'term', 'chat'], z=['chat', 'web', 'set', 'music', 'term'], focus='term')
    o['shortcuts'] = L
    return o

# ---- Making the files

def shoot(job):
    """Saves a page as a picture. Chrome sometimes writes nothing, so it gets three tries."""
    path, html, (width, height) = job
    with open(path + '.html', 'w') as file:
        file.write(html)
    for attempt in range(3):
        profile = f'{path}-profile{attempt}'
        subprocess.run([CHROME, '--headless=new', f'--user-data-dir={profile}', '--hide-scrollbars', '--force-device-scale-factor=1',
                        f'--window-size={width},{height}', f'--screenshot={path}.png', 'file://' + os.path.abspath(path + '.html')],
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=90)
        shutil.rmtree(profile, ignore_errors=True)
        if os.path.exists(path + '.png'):
            return
    raise SystemExit(f'Chrome did not draw {path}')


def wallpaper(name, flip):
    """Soft waves in one color, and the same picture blurred for what is seen through glass."""
    def mix(color, t, to=255):
        return '#' + ''.join('%02x' % round(int(color[i:i + 2], 16) * (1 - t) + to * t) for i in (1, 3, 5))

    def gradient(i, a, b):
        return f'<linearGradient id="{i}" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="{a}"/><stop offset="1" stop-color="{b}"/></linearGradient>'
    c = WALL[name]
    defs = gradient('a', mix(c, .2), c) + gradient('b', mix(c, .26), mix(c, .02)) + gradient('c', mix(c, .05, 60), mix(c, .2)) + gradient('d', mix(c, .3), mix(c, .06))
    body = ('<rect width="1242" height="802" fill="url(#a)"/><path d="M-20 520C240 300 520 620 800 420S1150 120 1270 160V820H-20Z" fill="url(#b)"/>'
            '<path d="M-20 660C260 470 520 740 820 560S1160 300 1270 330V820H-20Z" fill="url(#c)"/>'
            '<path d="M-20 760C280 640 560 830 860 690S1170 500 1270 520V820H-20Z" fill="url(#d)"/>')
    if flip:
        body = f'<g transform="translate(1242,0) scale(-1,1)">{body}</g>'
    path = f'wallpapers/{name}{flip}'
    shoot((path, f'<!doctype html><style>*{{margin:0}}svg{{display:block}}</style><svg width="1242" height="802" xmlns="http://www.w3.org/2000/svg"><defs>{defs}</defs>{body}</svg>', (1242, 802)))
    Image.open(path + '.png').convert('RGB').filter(ImageFilter.GaussianBlur(26)).save(path + 'b.png')


PAGE = ('<!doctype html><meta charset=utf-8><style>*{margin:0}body{width:3600px;display:flex;flex-wrap:wrap;background:#fff}svg{display:block}</style>')


def pages(name, scene):
    """The scene's pages of twelve different frames, and which of those frames plays when."""
    look.sc = name
    look.uid = 'q'
    known, different, order = {}, [], []
    for f in frames(scene):
        body = frame(*f)
        if body not in known:
            known[body] = len(different)
            different.append(f)
        order.append(known[body])
    different.append((dict(bare=1, ws=dict(c=1)), None))
    jobs = []
    for p in range(0, len(different), 12):
        html = PAGE
        for i, f in enumerate(different[p:p + 12]):
            look.uid = f'n{i}'
            html += ('<svg width=1200 height=800 viewBox="0 0 1200 800" xmlns="http://www.w3.org/2000/svg">'
                     + (f'<defs>{DEFS}</defs>' if i == 0 else '') + frame(*f) + '</svg>')
        jobs.append((f'{name}-{p // 12}', html, (3600, 3200)))
    return jobs, order, len(different)


def encode(job):
    """Cuts the pages up and writes the WebP. A frame that stays for a while is kept lossless."""
    from PIL import _webp
    name, order, count, target = job
    cut = []
    for i in range(count):
        if i % 12 == 0:
            page = Image.open(f'{name}-{i // 12}.png').convert('RGB')
        x, y = i % 12 % 3 * W, i % 12 // 3 * H
        cut.append(page.crop((x, y, x + W, y + H)))
    # The loop fades through the empty desktop. Workspaces ends where it began.
    if name != 'workspaces':
        last, empty, first = cut[order[-1]], cut[-1], cut[order[0]]
        for j in range(10):
            a, b, t = (last, empty, (j + 1) / 5) if j < 5 else (empty, first, (j - 4) / 5.5)
            order.append(len(cut))
            cut.append(Image.blend(a, b, io(t)))
    corners = Image.new('L', (W * 4, H * 4), 0)
    ImageDraw.Draw(corners).rounded_rectangle((0, 0, W * 4 - 1, H * 4 - 1), 28 * 4, fill=255)
    corners = corners.resize((W, H), Image.LANCZOS)
    held = []
    for i in order:
        if held and held[-1][0] == i:
            held[-1][1] += 1000 // FPS
        else:
            held.append([i, 1000 // FPS])
    encoder = _webp.WebPAnimEncoder((W, H), 0, 0, False, 9, 17, False, False)
    clock = 0
    for i, length in held:
        picture = cut[i].copy()
        picture.putalpha(corners)
        encoder.add(picture.getim(), clock, length >= 280, 86, 100, 3)
        clock += length
    encoder.add(None, clock, False, 86, 100, 0)
    path = os.path.join(target, name + '.webp')
    with open(path, 'wb') as file:
        file.write(encoder.assemble('', b'', b''))
    return f'{path}  {clock / 1000:.1f} s  {os.path.getsize(path) / 1e6:.1f} MB'


def main(target, *names):
    every = scenes()
    unknown = [n for n in names if n not in every]
    if unknown:
        raise SystemExit(f'No such scene {", ".join(unknown)}. There are {", ".join(every)}.')
    target = os.path.abspath(target)
    os.makedirs(target, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='readme-pictures-') as work:
        os.chdir(work)
        os.mkdir('wallpapers')
        with ThreadPoolExecutor(5) as pool:
            list(pool.map(lambda job: wallpaper(*job), [(n, flip) for n in WALL for flip in (0, 1)]))
        jobs, meta = [], []
        for name in names or every:
            shots, order, count = pages(name, every[name])
            jobs += shots
            meta.append((name, order, count, target))
        with ThreadPoolExecutor(7) as pool:
            list(pool.map(shoot, jobs))
        with ProcessPoolExecutor(5, mp_context=multiprocessing.get_context('fork')) as pool:
            for line in pool.map(encode, meta):
                print(line)
        os.chdir(target)


if __name__ == '__main__':
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(*sys.argv[1:])
