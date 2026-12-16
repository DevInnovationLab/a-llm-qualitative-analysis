"""LAYS quote report with student IDs and questions (local only, no API calls).

Called by LLM_OPEN_ANSWERS.do after `qual report`, with qual's own Python:
    <qual>/.venv/bin/python build_report_ids.py <kind> <project dir> <crosswalk.csv> [answer_key.csv]

kind = comentarios | respuestas. Reads the codes Claude gave (outputs/codings.jsonl,
through dilqual) and joins them, ON THIS MACHINE, with the crosswalk Stata saved on
Box (anonymous id -> student_id, question). Student IDs are never sent to Claude.

Writes <project>/outputs/quote_report_ids.html. It contains student IDs: keep it on
Box, do not put it on GitHub.
"""

from __future__ import annotations

import html
import sys
from pathlib import Path

import pandas as pd

from dilqual.config import Project
from dilqual.results import load_results

esc = html.escape

CSS = """
body{font-family:system-ui,-apple-system,Segoe UI,sans-serif;max-width:1180px;margin:24px auto;
 padding:0 16px;color:#1f2430;line-height:1.45}
h1{font-size:1.5em}h2{font-size:1.2em;margin-top:0}h3{font-size:1.05em;margin:18px 0 6px}
.muted{color:#5b6475;font-size:.9em}.warn{color:#a3361b}
nav a{display:inline-block;margin:2px 8px 2px 0;font-size:.9em}
section{border-top:1px solid #dde2ea;margin-top:28px;padding-top:12px}
.def{background:#f4f6fa;padding:10px 14px;border-radius:6px;margin-bottom:10px}
table{border-collapse:collapse;width:100%;font-size:.9em;margin:6px 0 14px}
th,td{border:1px solid #dde2ea;padding:5px 8px;text-align:left;vertical-align:top}
th{background:#f4f6fa}
.ok{color:#1d7a3a;font-weight:600}.bad{color:#a3361b;font-weight:600}
.tag{display:inline-block;background:#e8eefc;border-radius:4px;padding:0 6px;margin:1px 2px;font-size:.85em}
details summary{cursor:pointer;color:#3b6fd8}
mark{background:#fff2a8}
.ids{font-family:ui-monospace,Menlo,monospace;font-size:.85em}
"""


def ids_cell(ids: list[str], show: int = 8) -> str:
    """Student IDs, the first few visible and the rest behind a click."""
    ids = sorted(ids)
    if len(ids) <= show:
        return f"<span class='ids'>{esc(', '.join(ids))}</span>"
    return (
        f"<span class='ids'>{esc(', '.join(ids[:show]))}</span> "
        f"<details><summary>+{len(ids) - show} more</summary>"
        f"<span class='ids'>{esc(', '.join(ids[show:]))}</span></details>"
    )


def highlight(text: str, quote: str) -> str:
    """Comment text with Claude's evidence quote highlighted (when found verbatim)."""
    t = esc(text)
    q = esc(str(quote or "")).strip()
    return t.replace(q, f"<mark>{q}</mark>", 1) if q and q in t else t


def load(project_dir: Path):
    project = Project(project_dir)
    res = load_results(project)
    seg = res.segments[["segment_id", "speakers", "text"]].rename(
        columns={"speakers": "speaker"}
    )
    codes = {c.id: c for c in res.codebook.codes}
    # Codes applied to each coded segment.
    applied = {}
    for sid, row in res.matrix.iterrows():
        if row.notna().any():
            applied[sid] = [c for c in res.codebook.codes if row.get(c.id) == 1]
    ev = res.evidence.merge(seg, on="segment_id", how="left")
    return project, res, seg, codes, applied, ev


def header(project, res, applied, note: str) -> list[str]:
    n_seg, n_coded, n_err = len(res.segments), len(applied), len(res.errors)
    out = [
        "<!doctype html><html><head><meta charset='utf-8'>"
        "<meta name='viewport' content='width=device-width,initial-scale=1'>"
        f"<title>{esc(project.config.name)}</title><style>{CSS}</style></head><body>",
        f"<h1>{esc(project.config.name)}</h1>",
        f"<p class='muted'>{n_coded} of {n_seg} segments coded · {len(res.codebook.codes)} codes · "
        "codes assigned by Claude: review before citing.</p>",
        f"<p class='warn'>Contains student IDs. Keep this file on Box; do not upload it to GitHub "
        f"or share it outside the team.</p><p class='muted'>{note}</p>",
    ]
    if n_err:
        out.append(
            f"<p class='warn'>{n_err} segments failed and are NOT in this report "
            "(see outputs/qual_code.log). Re-run the do-file to retry them.</p>"
        )
    return out


def code_nav(res) -> str:
    return (
        "<nav>"
        + "".join(
            f"<a href='#{esc(c.id)}'>{esc(c.name)}</a>" for c in res.codebook.codes
        )
        + "</nav>"
    )


def comentarios(project_dir: Path, crosswalk: Path) -> Path:
    project, res, seg, codes, applied, ev = load(project_dir)
    cw = pd.read_csv(crosswalk, dtype=str).fillna("")
    ev = ev.merge(cw, on="speaker", how="left")
    parts = header(
        project,
        res,
        applied,
        "Question: end-of-test comment typed by the enumerator (observaciones_encuesta, "
        "Foundational booklet). One row per comment; the highlighted part is the evidence "
        "Claude used for the code.",
    )
    parts.append(code_nav(res))
    for code in res.codebook.codes:
        q = ev[ev["code_id"] == code.id].sort_values(["grado", "student_id"])
        parts.append(
            f"<section id='{esc(code.id)}'><h2>{esc(code.name)}</h2>"
            f"<p class='muted'>{len(q)} comments</p><div class='def'>{esc(code.definition)}</div>"
        )
        if q.empty:
            parts.append("<p class='muted'>No comments with this code.</p></section>")
            continue
        parts.append(
            "<table><tr><th>Student ID</th><th>Grade</th><th>Question</th>"
            "<th>Comment</th><th>Why Claude applied the code</th></tr>"
        )
        for _, r in q.iterrows():
            text = str(r["text"]).split(": ", 1)[-1]  # drop the "C0001: " prefix
            parts.append(
                f"<tr><td class='ids'>{esc(r['student_id'])}</td><td>{esc(r['grado'])}</td>"
                f"<td>End-of-test comment</td><td>{highlight(text, r['evidence'])}</td>"
                f"<td class='muted'>{esc(str(r['rationale']))}</td></tr>"
            )
        parts.append("</table></section>")
    parts.append("</body></html>")
    out = project.outputs / "quote_report_ids.html"
    out.write_text("\n".join(parts), encoding="utf-8")
    return out


def respuestas(project_dir: Path, crosswalk: Path, answer_key: Path) -> Path:
    project, res, seg, codes, applied, ev = load(project_dir)
    cw = pd.read_csv(crosswalk, dtype=str).fillna("")
    key = pd.read_csv(answer_key, dtype=str).fillna("")
    for c in ("n_item", "n_correct"):
        key[c] = key[c].astype(int)

    # One row per anonymous answer id: question, answer, children and their IDs.
    per = (
        cw.groupby("speaker")
        .agg(
            instrumento=("instrumento", "first"),
            item=("item", "first"),
            answer=("answer", lambda s: s.value_counts().index[0]),
            n=("student_id", "size"),
            ids=("student_id", lambda s: sorted(set(s))),
        )
        .reset_index()
        .merge(key, on=["instrumento", "item"], how="left")
    )
    seg_of = dict(zip(seg["speaker"], seg["segment_id"]))
    per["segment_id"] = per["speaker"].map(seg_of)
    per["codes"] = per["segment_id"].map(lambda s: applied.get(s))

    parts = header(
        project,
        res,
        applied,
        "Foundational items 1-4: the child reads the number aloud and the enumerator writes "
        "what the child said, in words (so spelling there is the enumerator's). Advanced "
        "items: the child writes the number in words. 'Correct answer' is the number in "
        "words from the question; answers are compared after lower-casing and removing "
        "accents. Only answers that differ from the correct one were sent to Claude.",
    )

    # Answer key and accuracy per question.
    parts.append(
        "<section id='key'><h2>Answer key by question</h2><table><tr>"
        "<th>Booklet</th><th>Item</th><th>Question</th><th>Correct answer</th>"
        "<th>Children answering</th><th>Exactly correct</th><th>Other answers (distinct)</th></tr>"
    )
    for _, k in key.sort_values(["instrumento", "version", "item"]).iterrows():
        n_other = int(
            (per["item"].eq(k["item"]) & per["instrumento"].eq(k["instrumento"])).sum()
        )
        pct = 100 * k["n_correct"] / k["n_item"] if k["n_item"] else 0
        parts.append(
            f"<tr><td>{esc(k['instrumento'])}</td><td>{esc(k['item'])}</td><td>{esc(k['question'])}</td>"
            f"<td class='ok'>{esc(k['correct'])}</td><td>{k['n_item']}</td>"
            f"<td>{k['n_correct']} ({pct:.0f}%)</td><td><a href='#q-{esc(k['instrumento'])}-{esc(k['item'])}'>{n_other}</a></td></tr>"
        )
    parts.append("</table></section>")
    parts.append("<p><b>Codes:</b> " + code_nav(res) + "</p>")

    # View 1: by question, every non-correct answer with the codes Claude gave it.
    parts.append("<section><h2>Answers by question</h2>")
    for (inst, item), g in per.groupby(["instrumento", "item"], sort=True):
        k = g.iloc[0]
        parts.append(
            f"<h3 id='q-{esc(inst)}-{esc(item)}'>{esc(inst)} · {esc(item)} · {esc(k['question'])}</h3>"
            f"<p>Correct answer: <span class='ok'>{esc(k['correct'])}</span></p>"
            "<table><tr><th>Written answer</th><th>Exact match?</th><th>Children</th>"
            "<th>Codes</th><th>Student IDs</th></tr>"
        )
        for _, r in g.sort_values("n", ascending=False).iterrows():
            if r["codes"] is None:
                tags = "<span class='muted'>not coded yet</span>"
            else:
                tags = (
                    "".join(
                        f"<span class='tag'>{esc(c.name)}</span>" for c in r["codes"]
                    )
                    or "<span class='muted'>no code</span>"
                )
            parts.append(
                f"<tr><td>{esc(r['answer'])}</td><td class='bad'>No</td><td>{r['n']}</td>"
                f"<td>{tags}</td><td>{ids_cell(r['ids'])}</td></tr>"
            )
        parts.append("</table>")
    parts.append("</section>")

    # View 2: by code.
    ev = ev.merge(per.drop(columns=["segment_id"]), on="speaker", how="left")
    for code in res.codebook.codes:
        q = ev[ev["code_id"] == code.id].sort_values(
            ["instrumento", "item", "n"], ascending=[True, True, False]
        )
        parts.append(
            f"<section id='{esc(code.id)}'><h2>{esc(code.name)}</h2>"
            f"<p class='muted'>{len(q)} distinct answers, {int(q['n'].sum()) if len(q) else 0} children</p>"
            f"<div class='def'>{esc(code.definition)}</div>"
        )
        if q.empty:
            parts.append("<p class='muted'>No answers with this code.</p></section>")
            continue
        parts.append(
            "<table><tr><th>Question</th><th>Correct answer</th><th>Written answer</th>"
            "<th>Children</th><th>Student IDs</th><th>Why Claude applied the code</th></tr>"
        )
        for _, r in q.iterrows():
            parts.append(
                f"<tr><td>{esc(r['instrumento'])} · {esc(r['item'])}<br><span class='muted'>{esc(r['question'])}</span></td>"
                f"<td class='ok'>{esc(r['correct'])}</td><td>{esc(r['answer'])}</td><td>{r['n']}</td>"
                f"<td>{ids_cell(r['ids'])}</td><td class='muted'>{esc(str(r['rationale']))}</td></tr>"
            )
        parts.append("</table></section>")
    parts.append("</body></html>")
    out = project.outputs / "quote_report_ids.html"
    out.write_text("\n".join(parts), encoding="utf-8")
    return out


if __name__ == "__main__":
    kind, pdir, cw = sys.argv[1], Path(sys.argv[2]), Path(sys.argv[3])
    if kind == "comentarios":
        print(f"Wrote {comentarios(pdir, cw)}")
    elif kind == "respuestas":
        print(f"Wrote {respuestas(pdir, cw, Path(sys.argv[4]))}")
    else:
        sys.exit(f"Unknown kind {kind!r}: use comentarios or respuestas.")
