# Example: running `qual` from Stata (LAYS Colombia)

This folder shows how to drive `qual` from a Stata do-file. It comes from the LAYS
Colombia project, which uses it for Claude-assisted coding of the open-text fields in
the LAYS Foundational and Advanced booklets. The do-file:

1. prepares the data in Stata and writes the `qual` projects (config, anonymous
   transcripts, metadata);
2. runs `qual ingest`, `draft-codebook`, `code` and `report`;
3. builds an HTML report that links each code back to the student IDs, locally.

The pattern carries over to other Stata projects: anonymize in Stata, keep a
crosswalk on secure storage, call `qual` through `shell`, and join the IDs back
afterwards. The data-specific parts (variable names, file names, item lists) are
LAYS's and need to be changed for another survey.

In LAYS this pipeline is **standalone**: no `MASTER.do` calls it. Run it after the Fundamental
and Fundamental Avanzada HFC `MASTER.do` files have produced the day's de-identified,
corrected data.

## What it codes

| Project | Source | What is sent to Claude | One segment = |
|---|---|---|---|
| `comentarios` | Foundational booklet, `observaciones_encuesta` | The enumerator's free comment at the end of the test, with the child's grade. "No observations" comments are dropped first. | One comment about one child |
| `respuestas` | Foundational `item1`–`item4` (booklets v1–v5) and Advanced `q1_v1`, `q2_v1`, `q1_v2`, `q1_v5` | The question, the correct answer in words, a wrong answer, and how many children gave it | One distinct wrong answer to one item |

How `respuestas` works:

- **Foundational items 1–4:** the child reads a number aloud and the enumerator writes
  down in words what the child said, so any spelling in these answers is the
  enumerator's.
- **Advanced items:** the child writes the number in words, so the spelling is the
  child's.
- **Correct answers:** the do-file reads the number at the end of each item's variable
  label (for example `2. 76`) and turns it into Spanish words with `num2words`, which
  handles 0–999. The answer key is built automatically, so new booklet versions only
  need their item names added at the top of section 2.
- **What Claude sees:** answers are compared to the key after lower-casing and removing
  accents. Exact matches count as correct and are not sent to Claude. All other answers
  are grouped into distinct answers, and Claude sees each distinct answer once, with
  its count.

The research questions and context that guide Claude are in `config_comentarios.yml`
and `config_respuestas.yml`.

## Files

| File | Purpose |
|---|---|
| `LLM_OPEN_ANSWERS.do` | Main script: builds both `qual` projects, runs `qual`, then calls the report builder |
| `build_report_ids.py` | Joins Claude's codes to the student IDs and writes `quote_report_ids.html`. Runs locally and makes no API calls. |
| `config_comentarios.yml` | `qual` project config for `comentarios` (context, research questions, models). Contains no data. |
| `config_respuestas.yml` | `qual` project config for `respuestas`. Contains no data. |

## Setup (once per computer)

1. **Install `qual`.** Create the virtual environment inside your clone of this repo.
   The do-file calls `<qual clone>/.venv/bin/qual` and `<qual clone>/.venv/bin/python`.

   ```bash
   cd a-llm-qualitative-analysis
   uv sync          # or: python3 -m venv .venv && .venv/bin/pip install -e .
   ```

2. **Add the API key.** Copy `.env.example` to `.env` in the clone and set
   `ANTHROPIC_API_KEY`. That `.env` is git-ignored. Never put the key in the do-file.
   No Voyage key is needed, because the embedding pre-filter is off in both configs.

3. **Set your paths.** In the `Paths` block of `LLM_OPEN_ANSWERS.do`, set two globals.
   The do-file stops with a message if either is empty.

   | Global | Points to |
   |---|---|
   | `qualdir` | Your clone of `a-llm-qualitative-analysis` |
   | `boxhfc` | The `HFCs` folder on secure storage (Box), outside any git repository |

4. **Software.** You need Stata 19 (the do-file sets `version 19`). Python runs from
   `qual`'s own environment, which already has `pandas` and `dilqual`.

## How to run

1. Run the Fundamental and Fundamental Avanzada `MASTER.do` files so that today's data
   is in `02_data/01_raw` on Box.
2. Run `LLM_OPEN_ANSWERS.do`. It picks the newest
   `Foundational Booklet_use_*.dta` and `Advanced Foundational Booklet_deid_*.dta`
   files on its own.
3. Open `<Box>/HFCs/LLM Open Answers/<project>/outputs/quote_report_ids.html`.

The switches at the top of the do-file:

| Switch | Default | Effect |
|---|---|---|
| `run_llm` | `1` | `0` builds the project inputs and crosswalks only, with no Claude calls |
| `adopt_draft` | `1` | If a project has no `codebook.yaml`, adopt Claude's draft codebook as is, so that the first run can finish |
| `batch` | `0` | `1` codes through the Batch API: half the price, but slower |

For each project the do-file runs these steps:

```
qual ingest -> qual draft-codebook (only if there is no codebook.yaml)
            -> qual code --dry-run -> qual code -> qual report
            -> build_report_ids.py
```

Each step writes its output to `outputs/qual_<step>.log`, and the do-file prints that
log. If a step fails, the do-file stops and shows the log. If some segments fail (for
example, because the API credit ran out), `qual code` still exits successfully. In that
case the do-file prints a warning, and re-running it retries only the failed segments.

## Outputs (on Box, never on GitHub)

Everything below is written under `<Box>/HFCs/LLM Open Answers/`:

```
LLM Open Answers/
├── crosswalk_comentarios.dta / .csv   anonymous id -> key, student_id, grade
├── crosswalk_respuestas.dta / .csv    anonymous id -> key, student_id, item, answer
├── answer_key_respuestas.csv          correct answer per item + exact-match rate
├── comentarios/
│   ├── config.yaml                    copied from this folder on each run
│   ├── codebook.yaml                  the codebook in use
│   ├── transcripts/                   what is sent to Claude (anonymous) + metadata.csv
│   ├── outputs/
│   │   ├── quote_report_ids.html      <- open this one (contains student IDs)
│   │   ├── results.xlsx               qual's tables: summary, by grade, evidence, ...
│   │   ├── quote_report.html          qual's own report (no IDs)
│   │   ├── codebook_draft.yaml        Claude's proposed codebook
│   │   └── qual_*.log, report_ids.log
│   └── _archive/<date_time>/          earlier outputs and codebooks
└── respuestas/                        same layout
```

The two HTML reports differ as follows:

- **`comentarios`:** one table per code, showing each comment with Claude's evidence
  highlighted, its rationale, the grade, and the student ID.
- **`respuestas`:** first an answer-key table with each item's exact-match rate, then
  every wrong answer grouped by question with its codes, then the same answers grouped
  by code.

## Data protection

- **What leaves this machine:** only the comment or answer text, under an anonymous id
  (`C0001…` for comments, `A0001…` for answers). For `respuestas`, the item wording
  and its correct answer are sent too.
- **What never leaves this machine:** the submission key, `student_id`, school,
  enumerator and names. `build_report_ids.py` joins the IDs back from the crosswalks
  locally.
- **Where outputs live:** crosswalks and `quote_report_ids.html` contain student IDs, so
  they stay on Box. This repository is public. Its `.gitignore` ignores `outputs/`
  folders and `projects/*`, but not `.dta`, `.csv` or `.html` files elsewhere. Keep
  `boxhfc` outside the repository and never copy outputs into it.
- **Stable ids:** anonymous ids in `comentarios` are assigned in a random order with a
  fixed seed (`20261124`), so the same data always gets the same ids.

## Re-runs and cost

`qual` matches saved codes to segments by their position. If the text sent to Claude
changes, the old codes would land on the wrong segments. The do-file prevents this:

- **The transcript changed** (for example, because there is new data): the old
  `outputs/` folder is moved to `_archive/<date_time>/` and everything is coded again.
- **The config changed** (a `config_*.yml` in this folder was edited): the outputs *and*
  `codebook.yaml` are archived, and a new draft codebook is made.
- **Nothing changed:** only segments that are still missing are coded, so a re-run costs
  nothing extra.

## Status of the codebooks: first pass, not validated

With `adopt_draft = 1`, the first run uses Claude's draft codebook unreviewed. Treat
those results as exploratory. Before citing any numbers:

1. Review `outputs/codebook_draft.yaml` as a team, edit it, and save it as
   `codebook.yaml` in the project folder.
2. Re-run the do-file. `qual` recodes everything with the new codebook.
3. Check agreement with human coders (run from the `qual` clone):

   ```bash
   uv run qual validate -p "<Box>/HFCs/LLM Open Answers/<project>" --make-sample 60
   uv run qual validate -p "<Box>/HFCs/LLM Open Answers/<project>" --human coder1.xlsx coder2.xlsx
   ```
