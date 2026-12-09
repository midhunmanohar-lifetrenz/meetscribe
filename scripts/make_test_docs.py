#!/usr/bin/env python3
"""Builds docs/testing/TestCases.md and docs/testing/MeetScribe-Test-Cases.xlsx from
docs/testing/test_cases.py, with the latest results merged in:

  * unit tests:    build.noindex/unit-test-log.txt   (xcodebuild test output, filtered)
  * live checks:   docs/testing/live-results.json    (scripts/live-tests.sh merges into it)
  * manual checks: docs/testing/manual-results.json  (results observed by hand, with evidence)

Standard library only (the .xlsx is written as plain Office Open XML).
"""
import datetime
import html
import json
import os
import re
import sys
import zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TESTING = os.path.join(ROOT, "docs", "testing")
sys.path.insert(0, TESTING)
from test_cases import CASES, MODULES  # noqa: E402

TODAY = datetime.date.today().isoformat()


# ------------------------------------------------------------------ results
def unit_results():
    """{'ClassName': {'testName': 'passed'|'failed'}} from the filtered xcodebuild log."""
    path = os.path.join(ROOT, "build.noindex", "unit-test-log.txt")
    results = {}
    if not os.path.exists(path):
        return results, None
    summary = None
    for line in open(path):
        m = re.match(r"Test Case '-\[MeetScribeTests\.(\w+) (\w+)\]' (passed|failed)", line)
        if m:
            results.setdefault(m.group(1), {})[m.group(2)] = m.group(3)
        m = re.search(r"Executed (\d+) tests, with (\d+) failure", line)
        if m:
            summary = (int(m.group(1)), int(m.group(2)))
    return results, summary


def live_results():
    path = os.path.join(TESTING, "live-results.json")
    return json.load(open(path)) if os.path.exists(path) else {}


def manual_results():
    path = os.path.join(TESTING, "manual-results.json")
    return json.load(open(path)) if os.path.exists(path) else {}


def produced_live_checks():
    """Check names that scripts/live-tests.sh can record (others are not automated)."""
    script = open(os.path.join(ROOT, "scripts", "live-tests.sh")).read()
    return set(re.findall(r'record "((?:live|render): [^"]+)"', script))


def unit_log_date():
    path = os.path.join(ROOT, "build.noindex", "unit-test-log.txt")
    if not os.path.exists(path):
        return ""
    return datetime.datetime.fromtimestamp(os.path.getmtime(path)).strftime("%Y-%m-%d")


def automated_status(by, units):
    """Pass when every referenced suite (or Suite.test) ran and passed."""
    refs = []
    for part in re.split(r"[,;]", by):
        part = part.strip()
        m = re.match(r"(\w+Tests)(?:\.(\w+))?", part)
        if m:
            refs.append((m.group(1), m.group(2)))
        else:
            m = re.match(r"(test\w+)", part)
            if m and refs:
                refs.append((refs[-1][0], m.group(1)))
    if not refs:
        return None, ""
    failed, missing = [], []
    for suite, test in refs:
        suite_results = units.get(suite, {})
        if test:
            outcome = suite_results.get(test)
            if outcome is None:
                missing.append(f"{suite}.{test}")
            elif outcome != "passed":
                failed.append(f"{suite}.{test}")
        else:
            if not suite_results:
                missing.append(suite)
            failed += [f"{suite}.{t}" for t, o in suite_results.items() if o != "passed"]
    if failed:
        return "Fail", "Failed: " + ", ".join(failed)
    if missing:
        return "Not run", "Not found in the last run: " + ", ".join(missing)
    count = sum(len(units.get(s, {})) if not t else 1 for s, t in refs)
    return "Pass", f"{count} unit test{'s' if count != 1 else ''} passed"


def result_for(case, units, live, manual, produced, unit_date):
    """(status, actual, tested-on date) for one case."""
    by = case["by"]
    kind = case["type"]
    observed = manual.get(case["id"])
    if observed and observed.get("status") in ("Pass", "Fail"):
        return observed["status"], observed.get("actual", ""), observed.get("date", "")
    note = observed.get("actual", "") if observed else ""
    if kind == "Automated":
        status, actual = automated_status(by, units)
        actual = "; ".join(x for x in (actual, note) if x)
        return (status or "Not run"), actual, unit_date if status in ("Pass", "Fail") else ""
    checks = [c.strip() for c in by.split(",") if c.strip().startswith(("live:", "render:", "build.sh"))]
    if kind == "Scripted":
        if by.startswith("build.sh"):
            unit_ok = units and all(o == "passed" for s in units.values() for o in s.values())
            if not unit_ok:
                return "Fail", "Unit tests failed", unit_date
            return "Pending", "Unit tests and the release build pass; run scripts/build.sh --test --install", ""
        live_checks = [c for c in checks if c.startswith("live:")]
        missing = [c for c in live_checks if c not in produced]
        if missing:
            return "Manual", "Not automated yet (" + ", ".join(missing) + ")", ""
        found = [live[c] for c in live_checks if c in live]
        if len(found) < len(live_checks):
            return "Pending", "Run scripts/live-tests.sh" + (" --recording" if case["module"] in ("REC", "URL", "INS") else ""), ""
        date = max(f.get("date", "")[:10] for f in found)
        if all(f["status"] == "PASS" for f in found):
            return "Pass", "; ".join(f["detail"] for f in found), date
        return "Fail", "; ".join(f["detail"] for f in found if f["status"] != "PASS"), date
    # Manual
    renders = [c.split(":", 1)[1].strip() for c in checks if c.startswith("render:")]
    if renders and not note:
        note = "Rendered screen to compare with: " + ", ".join(renders)
    return "Manual", note, ""


# ----------------------------------------------------------------- markdown
def markdown(rows, unit_summary, live):
    counts = {}
    for row in rows:
        counts[row["status"]] = counts.get(row["status"], 0) + 1
    out = ["# MeetScribe test cases", ""]
    out.append(f"Last updated {TODAY}. Generated by `scripts/make_test_docs.py` from `docs/testing/test_cases.py`; "
               "the same cases with all columns are in `MeetScribe-Test-Cases.xlsx`.")
    out.append("")
    out.append("**Types.** *Automated*: unit tests (`scripts/build.sh --test`). *Scripted*: run on the app by "
               "`scripts/live-tests.sh` (add `--recording` for the checks that record). *Manual*: needs a person "
               "(macOS permission prompts, a real call, restarting Claude).")
    out.append("")
    out.append("## Summary")
    out.append("")
    out.append("| Status | Cases |")
    out.append("|---|---|")
    for status in ["Pass", "Fail", "Pending", "Manual", "Not run"]:
        if counts.get(status):
            out.append(f"| {status} | {counts[status]} |")
    out.append(f"| **Total** | **{len(rows)}** |")
    out.append("")
    if unit_summary:
        out.append(f"Unit tests: {unit_summary[0]} run, {unit_summary[1]} failed. "
                   f"Live checks: {sum(1 for v in live.values() if v['status'] == 'PASS')} of {len(live)} passed.")
        out.append("")
    out.append("*Pending* = scripted checks not run on the current build yet (run `scripts/live-tests.sh`, with "
               "`--recording` for those that record). *Manual* = for you; see the steps. Results observed by hand are kept "
               "in `docs/testing/manual-results.json` with their evidence.")
    for code, name in MODULES.items():
        module_rows = [r for r in rows if r["module"] == code]
        if not module_rows:
            continue
        out.append(f"## {name}")
        out.append("")
        out.append("| ID | Test case | Type | Priority | Status |")
        out.append("|---|---|---|---|---|")
        for r in module_rows:
            out.append(f"| {r['id']} | {r['title']} | {r['type']} | {r['priority']} | {r['status']} |")
        out.append("")
        for r in module_rows:
            out.append(f"### {r['id']} {r['title']}")
            out.append("")
            if r["pre"]:
                out.append(f"- **Preconditions:** {r['pre']}")
            out.append("- **Steps:** " + " ".join(f"({i}) {s}" for i, s in enumerate(r["steps"], 1)))
            out.append(f"- **Expected:** {r['expected']}")
            check = f" ({r['by']})" if r["by"] else ""
            out.append(f"- **Type:** {r['type']}{check} · **Priority:** {r['priority']}")
            result = f"- **Result:** {r['status']}"
            if r["actual"]:
                result += f": {r['actual']}"
            out.append(result)
            out.append("")
    return "\n".join(out) + "\n"


# --------------------------------------------------------------------- xlsx
def col_letter(index):
    letters = ""
    index += 1
    while index:
        index, rem = divmod(index - 1, 26)
        letters = chr(65 + rem) + letters
    return letters


def cell(ref, value, style):
    text = html.escape(str(value), quote=False).replace("\n", "&#10;")
    return f'<c r="{ref}" t="inlineStr" s="{style}"><is><t xml:space="preserve">{text}</t></is></c>'


STATUS_STYLE = {"Pass": 3, "Fail": 4, "Pending": 5, "Manual": 6, "Not run": 6}


def sheet_xml(headers, widths, rows, status_column=None, freeze=True, filter_=True, title_row=None):
    lines = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
             '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
             'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">']
    first_data = 2
    if freeze:
        lines.append('<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>')
    lines.append("<cols>" + "".join(f'<col min="{i + 1}" max="{i + 1}" width="{w}" customWidth="1"/>' for i, w in enumerate(widths)) + "</cols>")
    lines.append("<sheetData>")
    lines.append('<row r="1">' + "".join(cell(f"{col_letter(i)}1", h, 1) for i, h in enumerate(headers)) + "</row>")
    for r, row in enumerate(rows, start=first_data):
        cells = []
        for i, value in enumerate(row):
            style = 2
            if status_column is not None and i == status_column:
                style = STATUS_STYLE.get(value, 2)
            cells.append(cell(f"{col_letter(i)}{r}", value, style))
        lines.append(f'<row r="{r}">' + "".join(cells) + "</row>")
    lines.append("</sheetData>")
    if filter_ and rows:
        lines.append(f'<autoFilter ref="A1:{col_letter(len(headers) - 1)}{len(rows) + 1}"/>')
    lines.append('<pageMargins left="0.4" right="0.4" top="0.5" bottom="0.5" header="0.3" footer="0.3"/>')
    lines.append('<pageSetup orientation="landscape" fitToWidth="1" fitToHeight="0"/>')
    lines.append("</worksheet>")
    return "\n".join(lines)


STYLES = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
<fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font></fonts>
<fills count="7"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FF2F4F6F"/></patternFill></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFD7F0DB"/></patternFill></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFF8D2D0"/></patternFill></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFFFEFC2"/></patternFill></fill>
<fill><patternFill patternType="solid"><fgColor rgb="FFE8EAF0"/></patternFill></fill></fills>
<borders count="2"><border/><border><left style="thin"><color rgb="FFBFC5CF"/></left><right style="thin"><color rgb="FFBFC5CF"/></right><top style="thin"><color rgb="FFBFC5CF"/></top><bottom style="thin"><color rgb="FFBFC5CF"/></bottom></border></borders>
<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
<cellXfs count="7">
<xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
<xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf>
<xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="0" fontId="0" fillId="3" borderId="1" xfId="0" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="0" fontId="0" fillId="4" borderId="1" xfId="0" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="0" fontId="0" fillId="5" borderId="1" xfId="0" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
<xf numFmtId="0" fontId="0" fillId="6" borderId="1" xfId="0" applyFill="1" applyBorder="1" applyAlignment="1"><alignment vertical="top" wrapText="1"/></xf>
</cellXfs>
<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
</styleSheet>"""


def write_xlsx(path, sheets):
    """sheets: list of (name, sheet_xml)."""
    content_types = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
                     '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">',
                     '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>',
                     '<Default Extension="xml" ContentType="application/xml"/>',
                     '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>',
                     '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>',
                     '<Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>',
                     '<Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>']
    for i in range(len(sheets)):
        content_types.append(f'<Override PartName="/xl/worksheets/sheet{i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>')
    content_types.append("</Types>")
    workbook = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
                '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>']
    rels = ['<?xml version="1.0" encoding="UTF-8" standalone="yes"?>',
            '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">']
    for i, (name, _) in enumerate(sheets):
        workbook.append(f'<sheet name="{html.escape(name)}" sheetId="{i + 1}" r:id="rId{i + 1}"/>')
        rels.append(f'<Relationship Id="rId{i + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet{i + 1}.xml"/>')
    workbook.append("</sheets></workbook>")
    rels.append(f'<Relationship Id="rId{len(sheets) + 1}" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>')
    rels.append("</Relationships>")
    now = datetime.datetime.utcnow().strftime("%Y-%m-%dT%H:%M:%SZ")
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", "\n".join(content_types))
        z.writestr("_rels/.rels", '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                   '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
                   '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
                   '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>'
                   '<Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>'
                   "</Relationships>")
        z.writestr("docProps/core.xml", '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                   '<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties" '
                   'xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:dcterms="http://purl.org/dc/terms/" '
                   'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">'
                   "<dc:title>MeetScribe test cases</dc:title><dc:creator>MeetScribe</dc:creator>"
                   f'<dcterms:created xsi:type="dcterms:W3CDTF">{now}</dcterms:created>'
                   f'<dcterms:modified xsi:type="dcterms:W3CDTF">{now}</dcterms:modified>'
                   "</cp:coreProperties>")
        z.writestr("docProps/app.xml", '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
                   '<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"><Application>MeetScribe</Application></Properties>')
        z.writestr("xl/workbook.xml", "\n".join(workbook))
        z.writestr("xl/_rels/workbook.xml.rels", "\n".join(rels))
        z.writestr("xl/styles.xml", STYLES)
        for i, (_, xml) in enumerate(sheets):
            z.writestr(f"xl/worksheets/sheet{i + 1}.xml", xml)


def main():
    units, unit_summary = unit_results()
    live = live_results()
    manual = manual_results()
    produced = produced_live_checks()
    unit_date = unit_log_date()
    rows = []
    for case in CASES:
        status, actual, tested = result_for(case, units, live, manual, produced, unit_date)
        rows.append(dict(case, status=status, actual=actual, tested=tested))

    with open(os.path.join(TESTING, "TestCases.md"), "w") as f:
        f.write(markdown(rows, unit_summary, live))

    headers = ["ID", "Module", "Test case", "Preconditions", "Steps", "Expected result", "Type", "Checked by",
               "Priority", "Status", "Actual result / evidence", "Tested on", "Tester notes"]
    widths = [9, 16, 30, 30, 48, 48, 11, 30, 9, 10, 44, 12, 24]
    case_rows = []
    for r in rows:
        steps = "\n".join(f"{i}. {s}" for i, s in enumerate(r["steps"], 1))
        case_rows.append([r["id"], MODULES[r["module"]], r["title"], r["pre"], steps, r["expected"], r["type"],
                          r["by"], r["priority"], r["status"], r["actual"], r["tested"], ""])
    summary_rows = []
    for code, name in MODULES.items():
        mod = [r for r in rows if r["module"] == code]
        if not mod:
            continue
        def n(s):
            return sum(1 for r in mod if r["status"] == s)
        summary_rows.append([name, len(mod), n("Pass"), n("Fail"), n("Pending"), n("Manual"), n("Not run")])
    summary_rows.append(["Total", len(rows)] + [sum(1 for r in rows if r["status"] == s) for s in ["Pass", "Fail", "Pending", "Manual", "Not run"]])
    sheets = [
        ("Test cases", sheet_xml(headers, widths, case_rows, status_column=9)),
        ("Summary", sheet_xml(["Module", "Cases", "Pass", "Fail", "Pending", "Manual", "Not run"],
                              [28, 8, 8, 8, 10, 10, 10], [[str(v) for v in row] for row in summary_rows],
                              freeze=False, filter_=False)),
    ]
    write_xlsx(os.path.join(TESTING, "MeetScribe-Test-Cases.xlsx"), sheets)
    counts = {}
    for r in rows:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    print(f"{len(rows)} cases:", ", ".join(f"{k} {v}" for k, v in sorted(counts.items())))
    for r in rows:
        if r["status"] in ("Fail", "Not run"):
            print(f"  {r['id']} {r['status']}: {r['actual']}")


if __name__ == "__main__":
    main()
