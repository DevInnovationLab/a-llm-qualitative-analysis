/*******************************************************************************
  LLM_OPEN_ANSWERS.do  |  LAYS HFC - Claude analysis of open answers
--------------------------------------------------------------------------------
  Example: driving qual from Stata, as used in the LAYS Colombia project.
  Lives in examples/stata-colombia/ of a-llm-qualitative-analysis. Set the two
  paths in the Paths block below before running.

  Standalone: NOT called by any MASTER.do. Run it on its own, after the
  Fundamental and Fundamental Avanzada MASTERs have produced today's
  de-identified, corrected data (02_data/01_raw on Box).

  What it does
    Builds two projects for the DIL tool a-llm-qualitative-analysis ("qual",
    https://github.com/DevInnovationLab/a-llm-qualitative-analysis) and runs it:

    1. comentarios  Fundamental only: the enumerator's free comment at the end of
                    the test (observaciones_encuesta). The Avanzada form has no
                    comment field. "No observations" comments are removed first.
    2. respuestas   Fundamental + Avanzada: the open number items.
                    - Fundamental item1-4: the child READS a number aloud and the
                      enumerator writes what the child said, in words.
                    - Avanzada q1_v1 q2_v1 q1_v2 q1_v5: the child WRITES a number
                      in words.
                    The correct answer is the number in the question (read from
                    the item's variable label, e.g. "2. 76") written in words.
                    One segment per DISTINCT answer (lower-cased, accents
                    removed) that differs from the correct answer, with the
                    number of children who gave it.

    For each project: qual ingest -> draft-codebook (only if there is no
    codebook.yaml yet) -> code -> report, then build_report_ids.py adds the
    question and the 8-digit student_id to the HTML, locally.

  Outputs (Box: HFCs/LLM Open Answers/<project>/outputs/)
    quote_report_ids.html  <- open this one: codes with question, correct
                              answer (respuestas) and student IDs.
                              Contains student IDs: keep it on Box.
    results.xlsx           qual's tables (summary, by grade, evidence, ...)
    quote_report.html      qual's own report (no IDs, no question)
    Next to the projects: crosswalk_*.dta/.csv (anonymous id -> key,
    student_id) and answer_key_respuestas.csv (correct answer per item, with
    the share of children who gave it exactly).

  Data protection
    Only the comment / answer text (and, for respuestas, the item and its
    correct answer) is sent to Anthropic, with an anonymous id. No key,
    student_id, school, enumerator or name leaves this machine: the IDs are
    joined back locally from the crosswalks, which stay on Box.
    The API key is read by qual from its own .env (in the qual repo folder,
    git-ignored). Never write the key in this file.

  Re-runs
    qual matches its saved codes to segments by position, so whenever the
    text sent to Claude changes (new data, new wording) the old codes must
    not be reused. This file checks that: if the transcript or the config
    changed since the last run, the old outputs are moved to
    <project>/_archive/<date_time>/ and everything is coded again. If the
    config changed, the codebook is archived too and a new draft is made.
    If nothing changed, qual only codes what is missing (e.g. segments that
    failed for lack of API credit), so a re-run costs nothing extra.

  Codebook
    With adopt_draft = 1 and no codebook.yaml in a project, Claude's draft
    codebook is adopted AS IS so the run can finish. That is a first pass: the
    team should review outputs/codebook_draft.yaml, save the edited version as
    codebook.yaml, and re-run (qual recodes everything with the new codebook).
    Validate against human coders (qual validate) before using the results.

  Requirements
    qual installed in ${qualdir}/.venv (uv sync, or python3 -m venv .venv &&
    .venv/bin/pip install -e .), and ANTHROPIC_API_KEY in ${qualdir}/.env.
*******************************************************************************/

	clear all
	set more off
	version 19

* ---- Switches -----------------------------------------------------------------

	local run_llm     1   // 0 = only build the project inputs, no Claude calls
	local adopt_draft 1   // 1 = no codebook.yaml -> adopt Claude's draft (first pass)
	local batch       0   // 1 = Batch API for coding (half price, slower)

* ---- Paths (set these two) ----------------------------------------------------
*   qualdir  your clone of a-llm-qualitative-analysis (this file is in its
*            examples/stata-colombia/ folder)
*   boxhfc   the HFCs folder on secure storage (Box): where the input data is
*            and where the outputs go. Never inside a git repository.

	global qualdir ""
	global boxhfc  ""

	if `"${qualdir}"' == "" | `"${boxhfc}"' == "" {
		di as error "Set qualdir and boxhfc in the Paths block of this do-file first."
		exit 198
	}

	global code_llm "${qualdir}/examples/stata-colombia"
	global qual     "${qualdir}/.venv/bin/qual"
	global qualpy   "${qualdir}/.venv/bin/python"
	global llmdir   "${boxhfc}/LLM Open Answers"
	capture mkdir "${llmdir}"


********************************************************************************
**#  0. Helper programs
********************************************************************************

* Newest file matching a pattern in a folder (dated names sort by date).
	capture program drop latest_file
	program define latest_file, rclass
		args dir pattern
		local files : dir "`dir'" files "`pattern'"
		local files : list sort files
		local n : word count `files'
		if `n' == 0 {
			di as error "No file `pattern' in `dir'"
			exit 601
		}
		local f : word `n' of `files'
		return local file "`dir'/`f'"
	end

* Same content? (checksum + length). r(same) = 1 if both files exist and match.
	capture program drop same_file
	program define same_file, rclass
		args f1 f2
		return scalar same = 0
		capture confirm file "`f1'"
		if _rc exit
		capture confirm file "`f2'"
		if _rc exit
		quietly checksum "`f1'"
		local c1 = r(checksum)
		local l1 = r(filelen)
		quietly checksum "`f2'"
		if `c1' == r(checksum) & `l1' == r(filelen) return scalar same = 1
	end

* Move a project's outputs (and, with "all", its codebook) to _archive/<stamp>.
	capture program drop archive_project
	program define archive_project
		args P what
		local stamp : di %tcCCYY-NN-DD-HH.MM.SS clock("`c(current_date)' `c(current_time)'", "DMYhms")
		local A "`P'/_archive/`stamp'"
		capture mkdir "`P'/_archive"
		capture mkdir "`A'"
		capture confirm file "`P'/outputs/codings.jsonl"
		if !_rc {
			shell mv "`P'/outputs" "`A'/outputs"
			capture mkdir "`P'/outputs"
			di as error "  Old outputs moved to `A'/outputs (codes are redone)."
		}
		capture confirm file "`P'/codebook.yaml"
		if !_rc & "`what'" == "all" {
			copy "`P'/codebook.yaml" "`A'/codebook.yaml"
			erase "`P'/codebook.yaml"
			di as error "  Config changed: codebook moved to `A' (a new draft is made)."
		}
	end

* Project folder: config from GitHub, transcripts/ and outputs/ subfolders.
* Sets global cfg_changed_<name> = 1 if the config differs from the last run.
	capture program drop make_project
	program define make_project
		args name
		local P "${llmdir}/`name'"
		capture mkdir "`P'"
		capture mkdir "`P'/transcripts"
		capture mkdir "`P'/outputs"
		global cfg_changed_`name' = 0
		capture confirm file "`P'/config.yaml"
		if !_rc {
			same_file "${code_llm}/config_`name'.yml" "`P'/config.yaml"
			if !r(same) global cfg_changed_`name' = 1
		}
		copy "${code_llm}/config_`name'.yml" "`P'/config.yaml", replace
	end

* Put a freshly exported transcript in place. If it, or the config, differs
* from the last run, archive the old codes first (qual matches codes by
* segment position, so old codes must never be reused on new text).
	capture program drop stage_transcript
	program define stage_transcript
		args name newfile
		local P   "${llmdir}/`name'"
		local old "`P'/transcripts/`name'.csv"
		same_file "`newfile'" "`old'"
		local same = r(same)
		if ${cfg_changed_`name'} {
			di as error "`name': config changed since the last run."
			archive_project "`P'" all
		}
		else if !`same' {
			di as error "`name': the text sent to Claude changed since the last run."
			archive_project "`P'" outputs
		}
		else di as txt "`name': same input as the last run (only missing segments are coded)."
		copy "`newfile'" "`old'", replace
		erase "`newfile'"
	end

* Spanish words for an integer 0-999 (accents included), in r(words).
	capture program drop num2words
	program define num2words, rclass
		args n
		local u0 "cero uno dos tres cuatro cinco seis siete ocho nueve"
		local t1 "diez once doce trece catorce quince dieciséis diecisiete dieciocho diecinueve"
		local t2 "veinte veintiuno veintidós veintitrés veinticuatro veinticinco veintiséis veintisiete veintiocho veintinueve"
		local tens "x x treinta cuarenta cincuenta sesenta setenta ochenta noventa"
		local hund "ciento doscientos trescientos cuatrocientos quinientos seiscientos setecientos ochocientos novecientos"
		if `n' < 0 | `n' > 999 | `n' != int(`n') {
			di as error "num2words: `n' is outside 0-999"
			exit 198
		}
		local h = floor(`n' / 100)
		local r = mod(`n', 100)
		local w ""
		if `h' > 0 {
			if `n' == 100 local w "cien"
			else local w : word `h' of `hund'
		}
		if `r' > 0 | `n' == 0 {
			if `r' < 10      local rw : word `= `r' + 1' of `u0'
			else if `r' < 20 local rw : word `= `r' - 9' of `t1'
			else if `r' < 30 local rw : word `= `r' - 19' of `t2'
			else {
				local rw : word `= floor(`r' / 10)' of `tens'
				if mod(`r', 10) > 0 {
					local uw : word `= mod(`r', 10) + 1' of `u0'
					local rw "`rw' y `uw'"
				}
			}
			local w = ustrtrim("`w' `rw'")
		}
		return local words "`w'"
	end

* Run a shell command whose output goes to a log; stop with the log if it failed.
* Reads the log with macval(): qual's output contains backticks (e.g.
* "re-run `qual code`"), which Stata would otherwise try to expand (r(132)).
	capture program drop check_log
	program define check_log
		args log label
		type "`log'"
		tempname fh
		file open `fh' using "`log'", read text
		local status ""
		local retry  0
		file read `fh' line
		while r(eof) == 0 {
			if substr(`"`macval(line)'"', 1, 5) == "exit=" local status = substr(`"`macval(line)'"', 6, .)
			if strpos(`"`macval(line)'"', "segments failed") | strpos(`"`macval(line)'"', "to retry failed segments") local retry 1
			file read `fh' line
		}
		file close `fh'
		if "`status'" != "0" {
			di as error "`label' failed (see `log')"
			exit 198
		}
		* qual code exits 0 even when some segments fail (e.g. no API credit):
		* the reports are still built, from the segments that were coded.
		if `retry' di as error "WARNING: `label' left failed segments. Fix the cause (see `log') and re-run this do-file: only the failed segments are retried."
	end

	capture program drop qual_step
	program define qual_step
		args P step opts
		local log "`P'/outputs/qual_`step'.log"
		shell "${qual}" `step' -p "`P'" `opts' > "`log'" 2>&1 && echo exit=0 >> "`log'" || echo exit=1 >> "`log'"
		check_log "`log'" "qual `step' for `P'"
	end


	latest_file "${boxhfc}/Fundamental/02_data/01_raw" "Foundational Booklet_use_*.dta"
	local fund_file "`r(file)'"
	latest_file "${boxhfc}/Fundamental Avanzada/02_data/01_raw" "Advanced Foundational Booklet_deid_*.dta"
	local avan_file "`r(file)'"
	di as txt "Fundamental data: `fund_file'" _n "Avanzada data:    `avan_file'"


********************************************************************************
**#  1. comentarios - Fundamental end-of-test comments
********************************************************************************

	make_project comentarios
	local P "${llmdir}/comentarios"

	use key student_id student_class observaciones_encuesta using "`fund_file'", clear
	gen strL text = ustrtrim(itrim(observaciones_encuesta))
	drop if text == ""

	* Normalized copy (lower case, no accents, no trailing punctuation) to
	* recognise the "no observations" comments.
	gen strL _norm = ustrto(ustrnormalize(ustrlower(text), "nfd"), "ascii", 2)
	replace _norm = ustrtrim(ustrregexra(_norm, "[\.\,;:!]+$", ""))
	gen byte null_comment = ustrregexm(_norm, ///
		"^(sin|no|si|ninguna|ninguno|no hubo)( (observacion|observaciones|observcion|observciones|novedad|novedades|noveda|comentario|comentarios|eventualidad|eventualidades))?$") ///
		| inlist(_norm, "n/a", "na")
	tab null_comment
	count if null_comment == 0
	di as result "comentarios: " r(N) " substantive comments sent to Claude"
	drop if null_comment

	* Anonymous id in random order (seeded, so ids are stable for the same data).
	set seed 20261124
	gen double _u = runiform()
	sort _u
	gen str5 speaker = "C" + string(_n, "%04.0f")
	gen str7 grado = "grado_" + string(student_class)

	* Crosswalk anonymous id -> submission key and student_id. Stays on Box;
	* used only to put the student_id in quote_report_ids.html.
	preserve
		keep speaker key student_id grado
		order speaker key student_id grado
		save "${llmdir}/crosswalk_comentarios.dta", replace
		export delimited using "${llmdir}/crosswalk_comentarios.csv", replace
	restore

	* What is sent to Claude: grade, anonymous id, comment text. No IDs.
	sort grado speaker
	export delimited grado speaker text using "${llmdir}/_new_comentarios.csv", replace
	stage_transcript comentarios "${llmdir}/_new_comentarios.csv"

	* Metadata: one row per transcript (= grade).
	preserve
		keep grado
		duplicates drop
		gen transcript_id = "comentarios__" + grado
		export delimited transcript_id grado using "`P'/transcripts/metadata.csv", replace
	restore


********************************************************************************
**#  2. respuestas - open number items, both booklets
********************************************************************************

	make_project respuestas
	local P "${llmdir}/respuestas"

	* Fundamental: item1-item4 of booklets v1-v5. Avanzada: the four word items.
	local fund_items ""
	forvalues v = 1/5 {
		forvalues i = 1/4 {
			local fund_items "`fund_items' item`i'_v`v'"
		}
	}
	local avan_items "q1_v1 q2_v1 q1_v2 q1_v5"

	* ---- Answer key: the number at the end of each item's label, in words ----
	tempfile key stack
	tempname kh
	postfile `kh' str11 instrumento str10 item str2 version int numero ///
		str60 correct str200 question using `key'
	foreach inst in fundamental avanzada {
		if "`inst'" == "fundamental" {
			local file  "`fund_file'"
			local items "`fund_items'"
		}
		else {
			local file  "`avan_file'"
			local items "`avan_items'"
		}
		use `items' using "`file'" in 1, clear
		foreach v of local items {
			local lab : variable label `v'
			if !ustrregexm(ustrtrim(`"`lab'"'), "([0-9]+)$") {
				di as error "`v': no number at the end of its label (`lab')"
				exit 198
			}
			local num = real(ustrregexs(1))
			num2words `num'
			local ver ""
			if ustrregexm("`v'", "_v([0-9]+)$") local ver = ustrregexs(1)
			if "`inst'" == "fundamental" {
				local itn ""
				if ustrregexm("`v'", "^item([0-9]+)_") local itn = ustrregexs(1)
				local q "Folleto fundamental v`ver', ítem `itn': el niño lee en voz alta el número `num' y el encuestador escribe lo que dijo"
			}
			else local q "Folleto avanzado v`ver': `lab' (el niño escribe el número en letras)"
			post `kh' ("`inst'") ("`v'") ("`ver'") (`num') ("`r(words)'") (`"`q'"')
		}
	}
	postclose `kh'

	* ---- Stack the answers, one row per child x item ----
	local first 1
	foreach inst in fundamental avanzada {
		if "`inst'" == "fundamental" {
			local file  "`fund_file'"
			local items "`fund_items'"
		}
		else {
			local file  "`avan_file'"
			local items "`avan_items'"
		}
		use key student_id `items' using "`file'", clear
		foreach v of local items {
			rename `v' a_`v'
		}
		reshape long a_, i(key) j(item) string
		gen str11 instrumento = "`inst'"
		if !`first' append using "`stack'"
		save "`stack'", replace
		local first 0
	}

	use "`stack'", clear
	rename a_ answer
	replace answer = ustrtrim(itrim(answer))
	drop if answer == ""
	gen strL norm = ustrto(ustrnormalize(ustrlower(answer), "nfd"), "ascii", 2)
	replace norm = ustrtrim(itrim(ustrregexra(norm, "[\.\,;:!]+$", "")))
	drop if inlist(norm, "-99", "-77", "-88", "")
	compress   // strL -> str# so the answers can be sort keys

	merge m:1 instrumento item using `key', assert(match using) keep(match) nogen
	gen correct_norm = ustrtrim(itrim(ustrto(ustrnormalize(ustrlower(correct), "nfd"), "ascii", 2)))
	gen byte is_correct = norm == correct_norm

	* Accuracy per item, for the answer key table in the HTML.
	preserve
		collapse (count) n_item = is_correct (sum) n_correct = is_correct, by(instrumento item)
		merge 1:1 instrumento item using `key', nogen
		replace n_item = 0 if missing(n_item)
		replace n_correct = 0 if missing(n_correct)
		gen pct_correct = round(100 * n_correct / n_item, 0.1)
		order instrumento item version numero correct question n_item n_correct pct_correct
		sort instrumento version item
		di as txt _n "Answer key and exact-match rate per item:"
		list instrumento item numero correct n_item pct_correct, noobs sep(0)
		export delimited using "${llmdir}/answer_key_respuestas.csv", replace
	restore

	bysort instrumento item: gen long n_item = _N
	drop if is_correct

	* One anonymous id per distinct non-correct answer, with the most common
	* original spelling and the number of children who gave it.
	bysort instrumento item norm: gen long n = _N
	bysort instrumento item norm answer: gen long n_spelling = _N
	bysort instrumento item norm (n_spelling answer): gen example = answer[_N]

	* Anonymous id: numbered over the distinct answers (by item, most frequent
	* first), then copied to every child who gave that answer.
	bysort instrumento item norm: gen byte _first = _n == 1
	gsort -_first instrumento item -n norm
	gen str5 speaker = "A" + string(_n, "%04.0f") if _first
	bysort instrumento item norm (speaker): replace speaker = speaker[_N]

	* Crosswalk, one row per child: anonymous id -> key, student_id, answer.
	* Stays on Box; used only to put the IDs in quote_report_ids.html.
	preserve
		keep speaker key student_id instrumento item answer norm
		order speaker key student_id instrumento item answer norm
		sort speaker student_id
		save "${llmdir}/crosswalk_respuestas.dta", replace
		export delimited using "${llmdir}/crosswalk_respuestas.csv", replace
	restore

	keep if _first
	sort speaker

	gen strL text = question + ". Respuesta correcta: '" + correct ///
		+ "'. Respuesta " + cond(instrumento == "fundamental", "registrada", "escrita") ///
		+ ": '" + example + "' (" + string(n) + cond(n == 1, " nino", " ninos") ///
		+ " de " + string(n_item) + ")."

	count
	di as result "respuestas: " r(N) " distinct non-correct answers sent to Claude"

	* What is sent to Claude: booklet, anonymous id, question + answer. No IDs.
	export delimited instrumento speaker text using "${llmdir}/_new_respuestas.csv", replace
	stage_transcript respuestas "${llmdir}/_new_respuestas.csv"

	preserve
		keep instrumento
		duplicates drop
		gen transcript_id = "respuestas__" + instrumento
		export delimited transcript_id instrumento using "`P'/transcripts/metadata.csv", replace
	restore


********************************************************************************
**#  3. Run qual on both projects, then the report with IDs
********************************************************************************

* Each step writes its console output to <project>/outputs/qual_<step>.log,
* shown below. A failed step stops this do-file with its log.

	if `run_llm' {
		foreach proj in comentarios respuestas {
			local P "${llmdir}/`proj'"
			di as result _n "==================== qual: `proj' ===================="

			qual_step "`P'" ingest

			capture confirm file "`P'/codebook.yaml"
			if _rc {
				qual_step "`P'" draft-codebook
				if `adopt_draft' {
					copy "`P'/outputs/codebook_draft.yaml" "`P'/codebook.yaml"
					di as error "`proj': Claude's DRAFT codebook adopted unreviewed (first pass)."
				}
				else {
					di as txt "`proj': review outputs/codebook_draft.yaml, save it as codebook.yaml, re-run."
					continue
				}
			}

			qual_step "`P'" code "--dry-run"
			if `batch' qual_step "`P'" code "--batch --wait"
			else       qual_step "`P'" code
			qual_step "`P'" report

			* Report with question, correct answer and student IDs (local, no API).
			local extra ""
			if "`proj'" == "respuestas" local extra `""${llmdir}/answer_key_respuestas.csv""'
			local log "`P'/outputs/report_ids.log"
			shell "${qualpy}" "${code_llm}/build_report_ids.py" `proj' "`P'" "${llmdir}/crosswalk_`proj'.csv" `extra' > "`log'" 2>&1 && echo exit=0 >> "`log'" || echo exit=1 >> "`log'"
			check_log "`log'" "build_report_ids.py for `proj'"
		}
	}

	di as result _n "Done. Open ${llmdir}/<project>/outputs/quote_report_ids.html (contains student IDs: keep on Box)."
