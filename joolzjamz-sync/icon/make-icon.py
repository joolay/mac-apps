#!/usr/bin/env python3
"""Draws icon-1024.png for JoolzJamz Sync (SD card with a music note). Needs: pip install cairocffi"""
import math, cairocffi as cairo
S = 1024
surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, S, S)
c = cairo.Context(surf)

def rrect(x, y, w, h, r):
    c.new_sub_path()
    c.arc(x + w - r, y + r, r, -math.pi / 2, 0)
    c.arc(x + w - r, y + h - r, r, 0, math.pi / 2)
    c.arc(x + r, y + h - r, r, math.pi / 2, math.pi)
    c.arc(x + r, y + r, r, math.pi, 3 * math.pi / 2)
    c.close_path()

# soft shadow under the tile
for i in range(14):
    c.set_source_rgba(0, 0, 0, 0.012)
    rrect(100 - i, 112 - i + 14, 824 + 2 * i, 824 + 2 * i, 185 + i)
    c.fill()

# tile
rrect(100, 100, 824, 824, 185)
g = cairo.LinearGradient(100, 100, 924, 924)
g.add_color_stop_rgb(0, 0.42, 0.25, 0.97)    # violet
g.add_color_stop_rgb(0.55, 0.20, 0.42, 0.96) # blue
g.add_color_stop_rgb(1, 0.08, 0.78, 0.90)    # cyan
c.set_source(g); c.fill_preserve()
c.save(); c.clip()
hl = cairo.LinearGradient(0, 100, 0, 560)
hl.add_color_stop_rgba(0, 1, 1, 1, 0.30); hl.add_color_stop_rgba(1, 1, 1, 1, 0)
c.set_source(hl); c.rectangle(100, 100, 824, 460); c.fill()
c.restore()
rrect(101.5, 101.5, 821, 821, 183.5)
c.set_source_rgba(1, 1, 1, 0.35); c.set_line_width(3); c.stroke()

# SD card (cut top-right corner)
cx, cy, w, h, r, cut = 512, 520, 430, 560, 40, 120
x0, y0 = cx - w / 2, cy - h / 2
def card_path():
    c.new_path()
    c.move_to(x0 + r, y0)
    c.line_to(x0 + w - cut, y0)
    c.line_to(x0 + w, y0 + cut)
    c.line_to(x0 + w, y0 + h - r)
    c.arc(x0 + w - r, y0 + h - r, r, 0, math.pi / 2)
    c.line_to(x0 + r, y0 + h)
    c.arc(x0 + r, y0 + h - r, r, math.pi / 2, math.pi)
    c.line_to(x0, y0 + r)
    c.arc(x0 + r, y0 + r, r, math.pi, 3 * math.pi / 2)
    c.close_path()
for i in range(10):                       # card shadow
    c.save(); c.translate(0, 18 + i * 2); card_path(); c.set_source_rgba(0.05, 0.05, 0.3, 0.035); c.fill(); c.restore()
card_path()
cg = cairo.LinearGradient(0, y0, 0, y0 + h)
cg.add_color_stop_rgb(0, 1, 1, 1); cg.add_color_stop_rgb(1, 0.90, 0.93, 1)
c.set_source(cg); c.fill()

# contacts along the bottom
for i in range(6):
    bx = x0 + 62 + i * 52
    rrect(bx, y0 + h - 118, 30, 78, 8)
    c.set_source_rgb(0.36, 0.30, 0.85)
    c.fill()

# music note (two beamed eighths)
c.save(); c.translate(cx - 6, cy - 62)
note = cairo.LinearGradient(-90, -120, 90, 120)
note.add_color_stop_rgb(0, 0.42, 0.25, 0.97); note.add_color_stop_rgb(1, 0.10, 0.62, 0.92)
c.set_source(note)
def head(x, y):
    c.save(); c.translate(x, y); c.rotate(-0.38); c.scale(1.28, 1); c.arc(0, 0, 44, 0, 2 * math.pi); c.restore(); c.fill()
head(-70, 98); head(78, 62)
c.set_line_width(20); c.set_line_cap(cairo.LINE_CAP_BUTT)
c.move_to(-34, 90); c.line_to(-34, -112); c.stroke()
c.move_to(114, 54); c.line_to(114, -150); c.stroke()
c.move_to(-44, -104); c.line_to(124, -152); c.line_to(124, -92); c.line_to(-44, -44); c.close_path(); c.fill()
c.restore()

surf.write_to_png("icon-1024.png")
