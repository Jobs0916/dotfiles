#!/usr/bin/env python3
"""
git-history-server.py

Captura el historial de commits de un repositorio Git y levanta un servicio web
local que lo muestra como un grafo horizontal: el tiempo avanza de izquierda a
derecha y las ramas/merges ocupan carriles verticales.

Al hacer clic en un commit se abre un popup con su información completa.

Uso:
    ./git-history-server.py
    ./git-history-server.py --repo ~/proyecto --port 9000
    ./git-history-server.py --branch main --limit 300
    ./git-history-server.py --no-browser --host 0.0.0.0

Solo usa la biblioteca estándar de Python 3.
"""

from __future__ import annotations

import argparse
import json
import shutil
import subprocess
import sys
import threading
import webbrowser
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

VERSION = "1.0.0"
DEFAULT_LIMIT = 800
MAX_LIMIT = 10000

# Campos separados por NUL y commits separados por NUL+NUL.
# El mensaje de un commit no puede contener NUL, así que el parseo es seguro.
# Campos separados por NUL; los commits se separan con el registro ASCII 0x1e.
# Los campos vacíos (%D, %b) no rompen el parseo, a diferencia de un separador
# doble NUL.
LOG_FORMAT = (
    "%H%x00%P%x00%an%x00%ae%x00%ad%x00%ar%x00%D%x00%s%x00%b%x1e"
)


class GitError(RuntimeError):
    pass


def git(root: Path, *args: str) -> str:
    """Ejecuta git y devuelve stdout como texto."""
    cmd = ["git", "-C", str(root), *args]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        raise GitError(proc.stderr.decode("utf-8", "replace").strip() or "git falló")
    return proc.stdout.decode("utf-8", "replace")


def git_bytes(root: Path, *args: str) -> bytes:
    cmd = ["git", "-C", str(root), *args]
    proc = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if proc.returncode != 0:
        raise GitError(proc.stderr.decode("utf-8", "replace").strip() or "git falló")
    return proc.stdout


def resolve_repo(path: str) -> Path:
    start = Path(path).expanduser().resolve()
    if not start.exists():
        raise GitError(f"no existe la ruta: {start}")
    if start.is_file():
        start = start.parent
    try:
        root = git(start, "rev-parse", "--show-toplevel").strip()
    except GitError as exc:
        raise GitError(f"{start} no parece un repositorio Git: {exc}") from exc
    return Path(root).resolve()


def read_commits(root: Path, branch: str | None, limit: int) -> dict[str, Any]:
    args = [
        "log",
        "--topo-order",
        "--date=iso-strict",
        "--encoding=UTF-8",
        "--no-color",
        f"--max-count={limit + 1}",
        "--pretty=format:" + LOG_FORMAT,
    ]
    if branch:
        if branch.startswith("-"):
            raise GitError("el nombre de la rama no puede empezar por '-'")
        args.append(branch)
    else:
        args.append("--all")
    args.append("--")

    raw = git_bytes(root, *args)

    commits: list[dict[str, Any]] = []
    for record in raw.split(b"\x1e"):
        # Git intercala un salto de línea entre commits.
        record = record.lstrip(b"\r\n")
        if not record.strip():
            continue
        fields = record.split(b"\x00")
        if len(fields) < 8:
            continue
        # El cuerpo puede ser el campo 9 o estar ausente si git lo omite.
        values = [field.decode("utf-8", "replace") for field in fields[:9]]
        while len(values) < 9:
            values.append("")
        values = values[:9]
        commit_hash, parents_raw, author, email, date, relative, refs_raw, subject, body = values
        parents = parents_raw.split() if parents_raw.strip() else []
        refs = [ref.strip() for ref in refs_raw.split(",") if ref.strip()]
        body = body.strip("\n")
        body_truncated = len(body) > 20000
        if body_truncated:
            body = body[:20000].rstrip() + "\n…"
        commits.append(
            {
                "hash": commit_hash,
                "short": commit_hash[:8],
                "parents": parents,
                "author": author,
                "email": email,
                "date": date,
                "relative": relative,
                "refs": refs_raw,
                "refsList": refs,
                "subject": subject,
                "body": body,
                "bodyTruncated": body_truncated,
            }
        )

    truncated = len(commits) > limit
    if truncated:
        commits = commits[:limit]

    try:
        head = git(root, "rev-parse", "--abbrev-ref", "HEAD").strip()
    except GitError:
        head = "HEAD"

    return {
        "repo": root.name,
        "path": str(root),
        "scope": f"rama {branch}" if branch else "todas las ramas",
        "head": head,
        "generatedAt": datetime.now().astimezone().isoformat(timespec="seconds"),
        "limit": limit,
        "truncated": truncated,
        "commits": commits,
    }


HTML = r"""<!DOCTYPE html>
<html lang="es">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Git History</title>
<style>
  :root {
    color-scheme: dark;
    --bg: #090d13;
    --bg-2: #0d131b;
    --panel: #111923;
    --panel-2: #0c131b;
    --line: #273548;
    --line-soft: #1a2634;
    --text: #e6edf3;
    --muted: #8b98a8;
    --muted-2: #657386;
    --accent: #58a6ff;
    --green: #3fb950;
    --red: #f85149;
    --yellow: #d29922;
    --purple: #bc8cff;
    --pink: #f778ba;
    --cyan: #39c5cf;
    --orange: #ffa657;
    --lane-h: 112px;
    --gap: 176px;
    --pad-x: 84px;
    --pad-y: 116px;
  }

  * { box-sizing: border-box; }
  [hidden] { display: none !important; }
  html, body { height: 100%; }
  body {
    margin: 0;
    min-height: 100%;
    overflow: hidden;
    display: flex;
    flex-direction: column;
    color: var(--text);
    background:
      radial-gradient(1100px 500px at 12% -10%, rgba(88,166,255,.11), transparent 60%),
      radial-gradient(900px 500px at 95% 0%, rgba(188,140,255,.08), transparent 55%),
      var(--bg);
    font-family: "Inter", "Segoe UI", system-ui, -apple-system, sans-serif;
    -webkit-font-smoothing: antialiased;
  }
  button, input { font: inherit; }
  button { color: inherit; }
  :focus-visible { outline: 2px solid var(--accent); outline-offset: 3px; }

  .topbar {
    height: 76px;
    flex: 0 0 auto;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 24px;
    padding: 0 24px;
    border-bottom: 1px solid var(--line-soft);
    background: rgba(9, 13, 19, .86);
    backdrop-filter: blur(18px);
    position: relative;
    z-index: 20;
  }
  .brand { display: flex; align-items: center; gap: 13px; min-width: 0; }
  .brand-mark {
    width: 38px; height: 38px; flex: 0 0 auto;
    border: 1px solid #30415a;
    border-radius: 11px;
    background: linear-gradient(145deg, #152236, #0c131c);
    display: grid; place-items: center;
    box-shadow: inset 0 1px 0 rgba(255,255,255,.06), 0 8px 22px rgba(0,0,0,.25);
  }
  .brand-mark span {
    width: 4px; height: 4px; border-radius: 50%;
    background: var(--accent); display: inline-block; margin: 1.5px;
    box-shadow: 0 0 8px rgba(88,166,255,.7);
  }
  .brand-row { display: flex; align-items: center; gap: 9px; }
  .brand h1 { margin: 0; font-size: 15px; letter-spacing: .01em; font-weight: 650; }
  .brand p {
    margin: 4px 0 0;
    max-width: min(54vw, 750px);
    overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
    color: var(--muted); font-size: 11.5px;
  }
  .live-dot {
    width: 6px; height: 6px; border-radius: 50%;
    background: var(--green); box-shadow: 0 0 8px rgba(63,185,80,.7);
    animation: pulse 2.4s ease-in-out infinite;
  }
  @keyframes pulse { 0%,100% { opacity: 1; } 50% { opacity: .35; } }

  .toolbar { display: flex; align-items: center; gap: 9px; flex: 0 0 auto; }
  .search {
    width: 255px; height: 36px;
    display: flex; align-items: center; gap: 8px;
    padding: 0 11px;
    border: 1px solid #28384c; border-radius: 9px;
    background: #0c141d;
    color: var(--muted);
    transition: border-color .15s, box-shadow .15s, width .2s;
  }
  .search:focus-within {
    border-color: #3c618b;
    box-shadow: 0 0 0 3px rgba(88,166,255,.10);
    width: 300px;
  }
  .search-icon { font-size: 19px; line-height: 1; color: var(--muted-2); transform: rotate(-15deg); }
  .search input {
    width: 100%; border: 0; outline: 0; background: transparent;
    color: var(--text); font-size: 12.5px;
  }
  .search input::placeholder { color: #5f6d80; }
  .button {
    height: 36px;
    display: inline-flex; align-items: center; justify-content: center; gap: 7px;
    border: 1px solid #28384c; border-radius: 9px;
    background: #111a25;
    color: #c8d4e2;
    padding: 0 12px;
    font-size: 12px;
    cursor: pointer;
    transition: background .15s, border-color .15s, transform .1s;
  }
  .button:hover { background: #162331; border-color: #3a4f69; }
  .button:active { transform: translateY(1px); }
  .button.active { border-color: #3c618b; color: #ddecff; background: #142238; }
  .button.small { height: 30px; padding: 0 10px; font-size: 11.5px; }

  .main { flex: 1 1 auto; min-height: 0; position: relative; }
  .viewport {
    position: absolute; inset: 0;
    overflow: auto;
    overscroll-behavior: contain;
    scrollbar-color: #35465c #0b1118;
    scrollbar-width: thin;
  }
  .viewport::-webkit-scrollbar { width: 11px; height: 11px; }
  .viewport::-webkit-scrollbar-track { background: #0b1118; }
  .viewport::-webkit-scrollbar-thumb {
    background: #2d3d52; border: 3px solid #0b1118; border-radius: 10px;
  }
  .viewport::-webkit-scrollbar-thumb:hover { background: #405675; }
  .viewport.dragging { cursor: grabbing; user-select: none; }
  .canvas { position: relative; min-width: 100%; min-height: 100%; }
  .axis { position: absolute; left: 0; right: 0; top: 0; height: 84px; pointer-events: none; }
  .tick {
    position: absolute; top: 38px;
    transform: translateX(-50%);
    color: #66758a;
    font: 10.5px/1 "SFMono-Regular", Consolas, "Liberation Mono", monospace;
    white-space: nowrap;
    letter-spacing: .02em;
  }
  .tick::after {
    content: "";
    position: absolute;
    left: 50%; top: 16px;
    width: 1px; height: 10px;
    background: linear-gradient(#40536b, transparent);
  }
  .edges { position: absolute; inset: 0; overflow: visible; pointer-events: none; }
  .nodes { position: absolute; inset: 0; }

  .commit {
    position: absolute;
    width: 44px; height: 44px;
    padding: 0; border: 0; background: none;
    transform: translate(-50%, -50%);
    cursor: pointer;
    z-index: 3;
  }
  .commit .dot {
    position: absolute; left: 50%; top: 50%;
    width: 17px; height: 17px;
    border-radius: 50%;
    background: var(--lane-color);
    border: 3px solid #0a1017;
    box-shadow: 0 0 0 1px var(--lane-color), 0 0 16px color-mix(in srgb, var(--lane-color) 55%, transparent);
    transform: translate(-50%, -50%);
    transition: transform .16s ease, box-shadow .16s ease;
  }
  .commit.merge .dot {
    width: 20px; height: 20px;
    border-width: 3px;
    box-shadow: 0 0 0 2px #0a1017, 0 0 0 3px var(--lane-color), 0 0 18px color-mix(in srgb, var(--lane-color) 50%, transparent);
  }
  .commit:hover .dot, .commit:focus-visible .dot {
    transform: translate(-50%, -50%) scale(1.28);
    box-shadow: 0 0 0 2px #0a1017, 0 0 0 3px var(--lane-color), 0 0 24px var(--lane-color);
  }
  .commit .label {
    position: absolute;
    top: 28px; left: 50%;
    width: 154px;
    transform: translateX(-50%);
    padding: 5px 6px 6px;
    border: 1px solid transparent;
    border-radius: 8px;
    background: rgba(10, 16, 23, .72);
    pointer-events: none;
    text-align: center;
    transition: background .15s, border-color .15s;
  }
  .commit:hover .label, .commit:focus-visible .label, .commit.selected .label {
    background: #111b27;
    border-color: #2c3e55;
  }
  .commit .hash {
    display: block;
    color: var(--lane-color);
    font: 10px/1.2 "SFMono-Regular", Consolas, "Liberation Mono", monospace;
    letter-spacing: .02em;
  }
  .commit .subject {
    display: block;
    margin-top: 3px;
    color: #c2cedb;
    font-size: 10.5px; line-height: 1.25;
    overflow: hidden; white-space: nowrap; text-overflow: ellipsis;
  }
  .commit .refs { display: flex; justify-content: center; gap: 3px; margin-top: 4px; overflow: hidden; }
  .ref {
    max-width: 68px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap;
    padding: 1px 4px; border-radius: 4px;
    border: 1px solid rgba(255,255,255,.10);
    background: rgba(255,255,255,.055);
    color: #9eacbc;
    font: 8.5px/1.3 "SFMono-Regular", Consolas, "Liberation Mono", monospace;
  }
  .ref.head { color: #b7e3ff; border-color: rgba(88,166,255,.4); background: rgba(88,166,255,.12); }
  .ref.tag { color: #ffe2a7; border-color: rgba(210,153,34,.4); background: rgba(210,153,34,.12); }
  .ref.remote { color: #d8c5ff; border-color: rgba(188,140,255,.35); background: rgba(188,140,255,.10); }
  .commit.dim { opacity: .16; }
  .commit.dim .label { background: transparent; }
  .commit.selected .dot { box-shadow: 0 0 0 3px #dcecff, 0 0 0 6px var(--lane-color), 0 0 26px var(--lane-color); }
  .commit.flash .dot { animation: flash .9s ease; }
  @keyframes flash {
    0%, 100% { transform: translate(-50%, -50%) scale(1); }
    35% { transform: translate(-50%, -50%) scale(1.6); box-shadow: 0 0 0 4px #fff, 0 0 32px var(--lane-color); }
  }
  .lane-label {
    position: absolute; left: 20px;
    transform: translateY(-50%);
    color: #3f5167;
    font: 9px/1 "SFMono-Regular", Consolas, monospace;
    pointer-events: none;
  }

  .state {
    position: absolute; inset: 0;
    display: grid; place-content: center; justify-items: center;
    gap: 12px; padding: 30px;
    color: var(--muted); text-align: center;
  }
  .state p { margin: 0; font-size: 13px; }
  .state.error { color: #ffb4ae; }
  .spinner {
    width: 24px; height: 24px; border-radius: 50%;
    border: 2px solid #26364a; border-top-color: var(--accent);
    animation: spin .8s linear infinite;
  }
  @keyframes spin { to { transform: rotate(360deg); } }

  .statusbar {
    height: 35px; flex: 0 0 auto;
    display: flex; align-items: center; justify-content: space-between; gap: 18px;
    padding: 0 24px;
    border-top: 1px solid var(--line-soft);
    background: #080c11;
    color: var(--muted-2);
    font: 10.5px/1.2 "SFMono-Regular", Consolas, "Liberation Mono", monospace;
  }
  .statusbar .hint { color: #4e5d70; }

  .popup {
    position: fixed;
    z-index: 60;
    width: min(475px, calc(100vw - 28px));
    max-height: min(72vh, 660px);
    overflow: auto;
    padding: 18px;
    border: 1px solid #33475f;
    border-radius: 15px;
    background:
      linear-gradient(150deg, rgba(23,35,49,.98), rgba(12,19,27,.99));
    box-shadow: 0 24px 80px rgba(0,0,0,.55), 0 0 0 1px rgba(88,166,255,.06) inset;
    animation: popin .14s ease-out;
    scrollbar-width: thin;
    scrollbar-color: #3c516b #101821;
  }
  @keyframes popin { from { transform: translateY(5px) scale(.985); } }
  .popup-top { display: flex; align-items: center; justify-content: space-between; gap: 12px; }
  .popup-kicker {
    display: flex; align-items: center; gap: 7px;
    color: var(--muted);
    font: 10px/1 "SFMono-Regular", Consolas, monospace;
    text-transform: uppercase; letter-spacing: .1em;
  }
  .dot-small {
    width: 7px; height: 7px; border-radius: 50%;
    background: var(--accent); box-shadow: 0 0 9px var(--accent);
  }
  .icon-button {
    width: 28px; height: 28px; border-radius: 8px;
    border: 1px solid transparent; background: transparent;
    color: #8998aa; cursor: pointer; font-size: 20px; line-height: 1;
  }
  .icon-button:hover { color: #fff; background: rgba(255,255,255,.06); border-color: #33475f; }
  .popup h2 {
    margin: 12px 0 0;
    font-size: 18px; line-height: 1.32; letter-spacing: -.01em;
    color: #f0f6fc;
    overflow-wrap: anywhere;
  }
  .popup .refs { justify-content: flex-start; flex-wrap: wrap; margin-top: 10px; }
  .popup .ref { max-width: 100%; font-size: 9.5px; padding: 2px 6px; }
  .popup-meta {
    display: grid; grid-template-columns: 1fr 1fr; gap: 11px 16px;
    margin-top: 16px; padding-top: 14px;
    border-top: 1px solid #213044;
  }
  .meta-label {
    color: #5c6b7e; font: 9px/1.3 "SFMono-Regular", Consolas, monospace;
    text-transform: uppercase; letter-spacing: .08em;
  }
  .meta-value { margin-top: 3px; color: #c3cfdd; font-size: 11.5px; overflow-wrap: anywhere; }
  .message { margin-top: 15px; }
  .message pre {
    margin: 0; padding: 11px 12px;
    max-height: 205px; overflow: auto;
    border: 1px solid #203044; border-radius: 9px;
    background: #091018;
    color: #aebccc;
    font: 11.5px/1.55 "SFMono-Regular", Consolas, "Liberation Mono", monospace;
    white-space: pre-wrap; overflow-wrap: anywhere;
  }
  .message .no-body { color: #5d6c7e; font-size: 11.5px; font-style: italic; }
  .parents { margin-top: 15px; }
  .parent-list { display: flex; flex-wrap: wrap; gap: 6px; margin-top: 6px; }
  .parent-link {
    border: 1px solid #2d4057; border-radius: 6px;
    background: #0d1721; color: #9fc8ef;
    padding: 4px 7px; cursor: pointer;
    font: 10px/1.2 "SFMono-Regular", Consolas, monospace;
  }
  .parent-link:hover { background: #152538; border-color: #44678d; }
  .parent-link:disabled { color: #647384; border-color: #243143; cursor: default; }
  .popup-actions {
    display: flex; align-items: center; gap: 10px;
    margin-top: 16px; padding-top: 13px;
    border-top: 1px solid #213044;
  }
  .copy-status { color: #79c98a; font-size: 10.5px; }
  .popup::-webkit-scrollbar { width: 8px; }
  .popup::-webkit-scrollbar-thumb { background: #3a4d65; border-radius: 8px; }

  @media (max-width: 760px) {
    .topbar { height: auto; padding: 12px 14px; align-items: flex-start; flex-direction: column; gap: 10px; }
    .brand p { max-width: 88vw; }
    .toolbar { width: 100%; }
    .search { flex: 1; width: auto; }
    .search:focus-within { width: auto; }
    .button-label { display: none; }
    .button { width: 38px; padding: 0; }
    .statusbar { padding: 0 12px; }
    .statusbar .hint { display: none; }
    .popup { left: 14px !important; top: 90px !important; width: calc(100vw - 28px); max-height: calc(100vh - 110px); }
  }
</style>
</head>
<body>
  <header class="topbar">
    <div class="brand">
      <div class="brand-mark" aria-hidden="true"><span></span><span></span><span></span></div>
      <div class="brand-copy">
        <div class="brand-row"><h1>Git History</h1><span class="live-dot" aria-hidden="true"></span></div>
        <p id="meta">Cargando repositorio…</p>
      </div>
    </div>
    <div class="toolbar">
      <label class="search" for="search">
        <span class="search-icon" aria-hidden="true">⌕</span>
        <input id="search" type="search" placeholder="Buscar commit, autor, hash…" autocomplete="off" spellcheck="false" aria-label="Buscar commits">
      </label>
      <button id="reverse" class="button" type="button" title="Invertir el orden temporal">
        <span aria-hidden="true">⇄</span><span class="button-label">Invertir tiempo</span>
      </button>
    </div>
  </header>

  <main class="main">
    <div id="loading" class="state"><div class="spinner" aria-hidden="true"></div><p>Cargando historial…</p></div>
    <div id="error" class="state error" role="alert" hidden></div>
    <div id="empty" class="state" hidden><p>No hay commits para mostrar.</p></div>
    <div id="viewport" class="viewport" hidden>
      <div id="canvas" class="canvas">
        <div id="axis" class="axis" aria-hidden="true"></div>
        <svg id="edges" class="edges" xmlns="http://www.w3.org/2000/svg" aria-hidden="true"></svg>
        <div id="nodes" class="nodes"></div>
      </div>
    </div>
  </main>

  <footer class="statusbar">
    <span id="status">Preparando…</span>
    <span class="hint">Clic en un commit para ver detalles · / para buscar · rueda o arrastre para desplazar</span>
  </footer>

  <div id="popup" class="popup" role="dialog" aria-modal="false" aria-labelledby="popup-title" hidden>
    <div class="popup-top">
      <div class="popup-kicker"><span class="dot-small" id="popup-dot" aria-hidden="true"></span><span id="popup-hash">commit</span></div>
      <button id="popup-close" class="icon-button" type="button" aria-label="Cerrar popup">×</button>
    </div>
    <h2 id="popup-title"></h2>
    <div id="popup-refs" class="refs"></div>
    <div id="popup-meta" class="popup-meta"></div>
    <div id="popup-message" class="message"></div>
    <div class="parents">
      <div class="meta-label">Padres</div>
      <div id="popup-parents" class="parent-list"></div>
    </div>
    <div class="popup-actions">
      <button id="copy-hash" class="button small" type="button">Copiar hash</button>
      <span id="copy-status" class="copy-status" role="status"></span>
    </div>
  </div>

<script>
(() => {
  "use strict";

  const LANE_H = 112;
  const GAP = 176;
  const PAD_X = 84;
  const PAD_Y = 116;
  const COLORS = [
    "#58a6ff", "#3fb950", "#d29922", "#bc8cff",
    "#39c5cf", "#f778ba", "#ffa657", "#7ee787",
    "#79c0ff", "#d2a8ff", "#ffd580", "#56d4dd"
  ];

  const $ = (selector) => document.querySelector(selector);
  const els = {
    meta: $("#meta"),
    loading: $("#loading"),
    error: $("#error"),
    empty: $("#empty"),
    viewport: $("#viewport"),
    canvas: $("#canvas"),
    axis: $("#axis"),
    edges: $("#edges"),
    nodes: $("#nodes"),
    status: $("#status"),
    search: $("#search"),
    reverse: $("#reverse"),
    popup: $("#popup"),
    popupHash: $("#popup-hash"),
    popupTitle: $("#popup-title"),
    popupRefs: $("#popup-refs"),
    popupMeta: $("#popup-meta"),
    popupMessage: $("#popup-message"),
    popupParents: $("#popup-parents"),
    popupClose: $("#popup-close"),
    copyHash: $("#copy-hash"),
    copyStatus: $("#copy-status")
  };

  const state = {
    data: null,
    commits: [],
    edges: [],
    maxLane: 0,
    reverse: false,
    filter: "",
    selected: null,
    selectedButton: null,
    nodeMap: new Map()
  };

  const colorFor = (lane) => COLORS[Math.abs(lane) % COLORS.length];
  const shortHash = (hash) => (hash || "").slice(0, 8);
  const hashWords = (n) => `${n} commit${n === 1 ? "" : "s"}`;

  function refClass(ref) {
    if (ref.includes("HEAD")) return "ref head";
    if (ref.startsWith("tag:")) return "ref tag";
    if (ref.includes("/")) return "ref remote";
    return "ref";
  }

  function makeRef(ref) {
    const span = document.createElement("span");
    span.className = refClass(ref);
    span.textContent = ref;
    span.title = ref;
    return span;
  }

  function formatFullDate(value) {
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return value || "—";
    return date.toLocaleString("es-ES", {
      day: "2-digit", month: "short", year: "numeric",
      hour: "2-digit", minute: "2-digit"
    });
  }

  function formatAxisDate(value) {
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return (value || "").slice(0, 10);
    return date.toLocaleDateString("es-ES", { day: "2-digit", month: "short", year: "2-digit" });
  }

  function allocateLane(active, start) {
    for (let i = start; i < active.length; i += 1) {
      if (active[i] === null) return i;
    }
    for (let i = 0; i < start; i += 1) {
      if (active[i] === null) return i;
    }
    active.push(null);
    return active.length - 1;
  }

  function layout() {
    const active = [];
    state.commits.forEach((commit, index) => {
      commit.index = index;
      let lane = active.indexOf(commit.hash);
      if (lane === -1) lane = allocateLane(active, 0);

      // Un merge puede dejar el mismo commit esperando en más de un carril.
      for (let i = 0; i < active.length; i += 1) {
        if (i !== lane && active[i] === commit.hash) active[i] = null;
      }
      commit.lane = lane;

      (commit.parents || []).forEach((parent, parentIndex) => {
        let target = active.indexOf(parent);
        if (target === -1) {
          target = parentIndex === 0 ? lane : allocateLane(active, lane + 1);
          active[target] = parent;
        }
      });

      if (active[lane] === commit.hash) active[lane] = null;
    });

    state.maxLane = state.commits.reduce((max, commit) => Math.max(max, commit.lane), 0);
    const byHash = new Map(state.commits.map((commit) => [commit.hash, commit]));
    state.edges = [];
    state.commits.forEach((commit) => {
      (commit.parents || []).forEach((parent) => {
        const target = byHash.get(parent);
        if (target) state.edges.push({ from: commit, to: target });
      });
    });
  }

  function xFor(commit) {
    const visualIndex = state.reverse
      ? state.commits.length - 1 - commit.index
      : commit.index;
    return PAD_X + visualIndex * GAP;
  }

  function renderAxis(width) {
    els.axis.replaceChildren();
    if (!state.commits.length) return;
    const step = Math.max(1, Math.ceil(state.commits.length / 9));
    for (let i = 0; i < state.commits.length; i += step) {
      const commit = state.commits[i];
      const tick = document.createElement("div");
      tick.className = "tick";
      tick.style.left = `${xFor(commit)}px`;
      tick.textContent = formatAxisDate(commit.date);
      els.axis.append(tick);
    }
  }

  function renderEdges(width, height) {
    els.edges.setAttribute("viewBox", `0 0 ${width} ${height}`);
    els.edges.setAttribute("width", String(width));
    els.edges.setAttribute("height", String(height));

    const parts = [];
    for (let lane = 0; lane <= state.maxLane; lane += 1) {
      const y = PAD_Y + lane * LANE_H;
      parts.push(
        `<line x1="34" y1="${y}" x2="${Math.max(34, width - 26)}" y2="${y}" ` +
        `stroke="#1b2939" stroke-width="1" stroke-dasharray="2 9" />`
      );
    }

    state.edges.forEach(({ from, to }) => {
      const x1 = from.x;
      const y1 = from.y;
      const x2 = to.x;
      const y2 = to.y;
      if (Math.abs(x1 - x2) < 0.5 && Math.abs(y1 - y2) < 0.5) return;
      const color = colorFor(to.lane);
      let path;
      if (Math.abs(y1 - y2) < 0.5) {
        path = `M ${x1.toFixed(2)} ${y1.toFixed(2)} L ${x2.toFixed(2)} ${y2.toFixed(2)}`;
      } else {
        const mid = (x1 + x2) / 2;
        path =
          `M ${x1.toFixed(2)} ${y1.toFixed(2)} ` +
          `C ${mid.toFixed(2)} ${y1.toFixed(2)}, ${mid.toFixed(2)} ${y2.toFixed(2)}, ` +
          `${x2.toFixed(2)} ${y2.toFixed(2)}`;
      }
      parts.push(
        `<path d="${path}" fill="none" stroke="${color}" stroke-width="2" ` +
        `stroke-linecap="round" opacity=".62" />`
      );
    });

    els.edges.innerHTML = parts.join("");
  }

  function renderNodes() {
    els.nodes.replaceChildren();
    state.nodeMap.clear();

    state.commits.forEach((commit) => {
      const button = document.createElement("button");
      button.type = "button";
      button.className = `commit${(commit.parents || []).length > 1 ? " merge" : ""}`;
      button.style.left = `${commit.x}px`;
      button.style.top = `${commit.y}px`;
      button.style.setProperty("--lane-color", colorFor(commit.lane));
      button.dataset.hash = commit.hash;
      button.setAttribute("aria-label", `Commit ${commit.short}: ${commit.subject || ""}`);

      const dot = document.createElement("span");
      dot.className = "dot";
      dot.setAttribute("aria-hidden", "true");

      const label = document.createElement("span");
      label.className = "label";

      const hash = document.createElement("span");
      hash.className = "hash";
      hash.textContent = commit.short;

      const subject = document.createElement("span");
      subject.className = "subject";
      subject.textContent = commit.subject || "(sin asunto)";
      subject.title = commit.subject || "";

      label.append(hash, subject);

      if ((commit.refsList || []).length) {
        const refs = document.createElement("span");
        refs.className = "refs";
        commit.refsList.slice(0, 2).forEach((ref) => refs.append(makeRef(ref)));
        if (commit.refsList.length > 2) {
          const more = document.createElement("span");
          more.className = "ref";
          more.textContent = `+${commit.refsList.length - 2}`;
          refs.append(more);
        }
        label.append(refs);
      }

      button.append(dot, label);
      button.addEventListener("click", (event) => {
        event.stopPropagation();
        openPopup(commit, button);
      });
      els.nodes.append(button);
      state.nodeMap.set(commit.hash, { commit, button });
    });
  }

  function render() {
    closePopup();
    const count = state.commits.length;
    if (!count) return;

    state.commits.forEach((commit) => {
      commit.x = xFor(commit);
      commit.y = PAD_Y + commit.lane * LANE_H;
    });

    const width = Math.max(
      els.viewport.clientWidth,
      PAD_X * 2 + Math.max(count - 1, 0) * GAP
    );
    const height = Math.max(
      els.viewport.clientHeight,
      PAD_Y + state.maxLane * LANE_H + 220
    );
    els.canvas.style.width = `${width}px`;
    els.canvas.style.height = `${height}px`;

    renderAxis(width);
    renderEdges(width, height);
    renderNodes();
    applyFilter();
    els.status.textContent = `${hashWords(count)} · ${state.maxLane + 1} carril${state.maxLane === 0 ? "" : "es"} · ${state.data.scope}`;
  }

  function applyFilter() {
    if (!state.data) return;
    const query = state.filter.trim().toLowerCase();
    let matches = 0;
    state.nodeMap.forEach(({ commit, button }) => {
      const haystack = [
        commit.hash,
        commit.subject,
        commit.author,
        commit.email,
        commit.refs,
        commit.body
      ].join(" ").toLowerCase();
      const visible = !query || haystack.includes(query);
      button.classList.toggle("dim", !visible);
      if (visible) matches += 1;
    });

    els.canvas.classList.toggle("filtering", Boolean(query));
    if (!query) {
      els.status.textContent = `${hashWords(state.commits.length)} · ${state.maxLane + 1} carril${state.maxLane === 0 ? "" : "es"} · ${state.data.scope}`;
    } else {
      els.status.textContent = `${matches} de ${state.commits.length} commits coinciden con “${state.filter.trim()}”`;
    }
  }

  function makeMeta(label, value) {
    const wrap = document.createElement("div");
    const labelEl = document.createElement("div");
    labelEl.className = "meta-label";
    labelEl.textContent = label;
    const valueEl = document.createElement("div");
    valueEl.className = "meta-value";
    valueEl.textContent = value;
    valueEl.title = value;
    wrap.append(labelEl, valueEl);
    return wrap;
  }

  function setSelected(button) {
    state.nodeMap.forEach(({ button: item }) => item.classList.remove("selected"));
    if (button) button.classList.add("selected");
  }

  function positionPopup(button) {
    if (!button || els.popup.hidden) return;
    const margin = 14;
    const gap = 14;
    const rect = button.getBoundingClientRect();
    const popupRect = els.popup.getBoundingClientRect();

    let left = rect.right + gap;
    if (left + popupRect.width > window.innerWidth - margin) {
      left = rect.left - popupRect.width - gap;
    }
    if (left < margin) {
      left = Math.max(margin, Math.min(
        window.innerWidth - popupRect.width - margin,
        rect.left + rect.width / 2 - popupRect.width / 2
      ));
    }

    let top = rect.top - 18;
    if (top + popupRect.height > window.innerHeight - margin) {
      top = window.innerHeight - popupRect.height - margin;
    }
    top = Math.max(margin, top);

    els.popup.style.left = `${Math.round(left)}px`;
    els.popup.style.top = `${Math.round(top)}px`;
  }

  function openPopup(commit, button) {
    state.selected = commit;
    state.selectedButton = button;
    setSelected(button);

    els.popupHash.textContent = shortHash(commit.hash);
    els.popupTitle.textContent = commit.subject || "(sin asunto)";
    els.popupRefs.replaceChildren();
    (commit.refsList || []).forEach((ref) => els.popupRefs.append(makeRef(ref)));

    els.popupMeta.replaceChildren(
      makeMeta("Autor", `${commit.author} <${commit.email}>`),
      makeMeta("Fecha", `${formatFullDate(commit.date)} · ${commit.relative}`),
      makeMeta("Hash", commit.hash),
      makeMeta("Padres", String((commit.parents || []).length))
    );

    els.popupMessage.replaceChildren();
    if (commit.body && commit.body.trim()) {
      const pre = document.createElement("pre");
      pre.textContent = commit.body;
      els.popupMessage.append(pre);
    } else {
      const empty = document.createElement("div");
      empty.className = "no-body";
      empty.textContent = "Sin mensaje adicional.";
      els.popupMessage.append(empty);
    }

    els.popupParents.replaceChildren();
    if (!(commit.parents || []).length) {
      const root = document.createElement("span");
      root.className = "no-body";
      root.textContent = "Commit raíz.";
      els.popupParents.append(root);
    } else {
      commit.parents.forEach((parent) => {
        const known = state.nodeMap.has(parent);
        const link = document.createElement("button");
        link.type = "button";
        link.className = "parent-link";
        link.textContent = shortHash(parent);
        link.disabled = !known;
        link.title = known ? `Ir al commit ${parent}` : "Fuera del historial mostrado";
        if (known) {
          link.addEventListener("click", () => focusCommit(parent));
        }
        els.popupParents.append(link);
      });
    }

    els.copyStatus.textContent = "";
    els.popup.style.visibility = "hidden";
    els.popup.hidden = false;
    positionPopup(button);
    els.popup.style.visibility = "";
  }

  function closePopup() {
    if (els.popup.hidden) return;
    els.popup.hidden = true;
    state.selected = null;
    state.selectedButton = null;
    setSelected(null);
  }

  function focusCommit(hash) {
    const entry = state.nodeMap.get(hash);
    if (!entry) return;
    closePopup();
    entry.button.scrollIntoView({ behavior: "smooth", block: "center", inline: "center" });
    entry.button.classList.add("flash");
    window.setTimeout(() => entry.button.classList.remove("flash"), 950);
    window.setTimeout(() => openPopup(entry.commit, entry.button), 380);
  }

  async function copyHash() {
    const hash = state.selected?.hash;
    if (!hash) return;
    try {
      await navigator.clipboard.writeText(hash);
      els.copyStatus.textContent = "Hash copiado";
    } catch {
      const area = document.createElement("textarea");
      area.value = hash;
      area.style.position = "fixed";
      area.style.opacity = "0";
      document.body.append(area);
      area.select();
      try {
        document.execCommand("copy");
        els.copyStatus.textContent = "Hash copiado";
      } catch {
        els.copyStatus.textContent = "No se pudo copiar";
      }
      area.remove();
    }
    window.setTimeout(() => { els.copyStatus.textContent = ""; }, 1800);
  }

  function openByHash(value) {
    if (!value) return;
    const target = state.commits.find((commit) =>
      commit.hash === value || commit.hash.startsWith(value)
    );
    if (!target) return;
    const entry = state.nodeMap.get(target.hash);
    if (!entry) return;
    entry.button.scrollIntoView({ block: "center", inline: "center" });
    openPopup(target, entry.button);
  }

  async function boot() {
    try {
      const response = await fetch("/api/commits", { cache: "no-store" });
      if (!response.ok) {
        const text = await response.text();
        throw new Error(text || `HTTP ${response.status}`);
      }
      const data = await response.json();
      state.data = data;
      state.commits = data.commits || [];
      document.title = `Git History · ${data.repo}`;
      els.meta.textContent = `${data.repo} · ${data.head} · ${data.scope} · ${hashWords(state.commits.length)}${data.truncated ? " (límite alcanzado)" : ""}`;
      els.loading.hidden = true;

      if (!state.commits.length) {
        els.empty.hidden = false;
        els.status.textContent = "Sin commits";
        return;
      }

      els.viewport.hidden = false;
      layout();
      render();

      const params = new URLSearchParams(window.location.search);
      let deepLink = params.get("commit") || "";
      if (!deepLink && window.location.hash.length > 1) {
        try {
          deepLink = decodeURIComponent(window.location.hash.slice(1));
        } catch {
          deepLink = window.location.hash.slice(1);
        }
      }
      if (deepLink) window.setTimeout(() => openByHash(deepLink), 180);
    } catch (error) {
      els.loading.hidden = true;
      els.error.hidden = false;
      els.error.textContent = `No se pudo cargar el historial: ${error.message}`;
      els.status.textContent = "Error";
    }
  }

  els.search.addEventListener("input", () => {
    state.filter = els.search.value;
    applyFilter();
  });

  els.reverse.addEventListener("click", () => {
    state.reverse = !state.reverse;
    els.reverse.classList.toggle("active", state.reverse);
    render();
  });

  els.popupClose.addEventListener("click", closePopup);
  els.copyHash.addEventListener("click", copyHash);

  document.addEventListener("click", (event) => {
    if (els.popup.hidden) return;
    if (els.popup.contains(event.target)) return;
    if (event.target.closest(".commit")) return;
    closePopup();
  });

  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape") {
      if (!els.popup.hidden) {
        closePopup();
      } else if (els.search.value) {
        els.search.value = "";
        state.filter = "";
        applyFilter();
      } else {
        els.search.blur();
      }
    }
    if (event.key === "/" && document.activeElement !== els.search) {
      event.preventDefault();
      els.search.focus();
    }
  });

  let drag = null;
  els.viewport.addEventListener("pointerdown", (event) => {
    if (event.button !== 0 || event.target.closest(".commit")) return;
    drag = {
      x: event.clientX,
      y: event.clientY,
      left: els.viewport.scrollLeft,
      top: els.viewport.scrollTop
    };
    els.viewport.classList.add("dragging");
    els.viewport.setPointerCapture(event.pointerId);
  });

  els.viewport.addEventListener("pointermove", (event) => {
    if (!drag) return;
    els.viewport.scrollLeft = drag.left - (event.clientX - drag.x);
    els.viewport.scrollTop = drag.top - (event.clientY - drag.y);
  });

  const stopDrag = (event) => {
    if (!drag) return;
    drag = null;
    els.viewport.classList.remove("dragging");
    if (event.pointerId !== undefined) {
      els.viewport.releasePointerCapture(event.pointerId);
    }
  };
  els.viewport.addEventListener("pointerup", stopDrag);
  els.viewport.addEventListener("pointercancel", stopDrag);

  els.viewport.addEventListener("wheel", (event) => {
    if (Math.abs(event.deltaY) > Math.abs(event.deltaX) &&
        els.viewport.scrollHeight <= els.viewport.clientHeight + 2) {
      els.viewport.scrollLeft += event.deltaY;
      event.preventDefault();
    }
  }, { passive: false });

  els.viewport.addEventListener("scroll", () => {
    if (state.selectedButton && !els.popup.hidden) positionPopup(state.selectedButton);
  }, { passive: true });

  window.addEventListener("resize", () => {
    if (state.selectedButton && !els.popup.hidden) positionPopup(state.selectedButton);
  });

  boot();
})();
</script>
</body>
</html>
"""


class HistoryHandler(BaseHTTPRequestHandler):
    html_bytes = b""
    payload_bytes = b""
    verbose = False

    def _send(self, status: int, body: bytes, content_type: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def do_GET(self) -> None:  # noqa: N802
        path = urlsplit(self.path).path
        if path in ("/", "/index.html"):
            self._send(200, self.html_bytes, "text/html; charset=utf-8")
        elif path == "/api/commits":
            self._send(200, self.payload_bytes, "application/json; charset=utf-8")
        elif path == "/favicon.ico":
            self._send(204, b"", "image/x-icon")
        else:
            self._send(404, "No encontrado.\n".encode("utf-8"), "text/plain; charset=utf-8")

    def do_HEAD(self) -> None:  # noqa: N802
        self.do_GET()

    def log_message(self, format: str, *args: Any) -> None:  # noqa: A002
        if self.verbose:
            super().log_message(format, *args)


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="git-history-server.py",
        description="Sirve un grafo horizontal del historial de commits de Git.",
    )
    parser.add_argument("--repo", default=".", help="ruta del repositorio (por defecto: .)")
    parser.add_argument("--branch", help="rama o revisión a mostrar (por defecto: todas)")
    parser.add_argument(
        "--limit", type=int, default=DEFAULT_LIMIT,
        help=f"número máximo de commits (por defecto: {DEFAULT_LIMIT})",
    )
    parser.add_argument("--port", type=int, default=8765, help="puerto HTTP (0 = automático)")
    parser.add_argument("--host", default="127.0.0.1", help="interfaz de escucha")
    parser.add_argument("--no-browser", action="store_true", help="no abrir el navegador")
    parser.add_argument("--verbose", action="store_true", help="mostrar peticiones HTTP")
    parser.add_argument("--version", action="version", version=f"%(prog)s {VERSION}")
    args = parser.parse_args(argv)
    if args.limit < 1 or args.limit > MAX_LIMIT:
        parser.error(f"--limit debe estar entre 1 y {MAX_LIMIT}")
    if args.port < 0 or args.port > 65535:
        parser.error("--port debe estar entre 0 y 65535")
    return args


def main(argv: list[str]) -> int:
    args = parse_args(argv)
    if not shutil.which("git"):
        print("Error: no se encontró el comando git.", file=sys.stderr)
        return 1

    try:
        root = resolve_repo(args.repo)
        data = read_commits(root, args.branch, args.limit)
    except GitError as exc:
        print(f"Error de Git: {exc}", file=sys.stderr)
        return 1

    payload = json.dumps(data, ensure_ascii=False).encode("utf-8")
    HistoryHandler.html_bytes = HTML.encode("utf-8")
    HistoryHandler.payload_bytes = payload
    HistoryHandler.verbose = args.verbose

    try:
        server = ThreadingHTTPServer((args.host, args.port), HistoryHandler)
    except OSError as exc:
        print(f"Error: no se pudo escuchar en {args.host}:{args.port}: {exc}", file=sys.stderr)
        print("Prueba con otro --port o usa --port 0 para elegir uno libre.", file=sys.stderr)
        return 1

    port = server.server_address[1]
    host = args.host
    if host in ("0.0.0.0", "::"):
        host = "127.0.0.1" if host == "0.0.0.0" else "::1"
    if ":" in host and not host.startswith("["):
        host = f"[{host}]"
    url = f"http://{host}:{port}/"

    print(f"Git History {VERSION}", flush=True)
    print(f"Repositorio : {root}", flush=True)
    print(f"Ámbito      : {data['scope']}", flush=True)
    print(f"Commits     : {len(data['commits'])}{' (limitados)' if data['truncated'] else ''}", flush=True)
    print(f"URL         : {url}", flush=True)
    print("Ctrl+C para detener.", flush=True)

    if not args.no_browser:
        timer = threading.Timer(0.7, lambda: webbrowser.open(url))
        timer.daemon = True
        timer.start()

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nDetenido.")
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
