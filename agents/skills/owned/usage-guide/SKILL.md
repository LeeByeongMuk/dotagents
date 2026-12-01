---
name: usage-guide
description: Create an illustrated end-user guide (사용 가이드, 매뉴얼, 사용 방법 안내서) as a 16:9 PDF and standalone HTML. Use for step-by-step instructions that help operators, merchants, or customers complete a task in a product.
---

# Usage Guide

Turn a product feature into a document its end users can follow alone: where to go, what to press, and what happens next. The reader never sees the code, the tickets, or the team's decisions, so the guide carries none of them.

## Inputs

Settle these before writing. Derive each one from the conversation, the repository, and the change just made. Ask only for what stays unknown and would change the document.

- Scope: the tasks the reader must be able to finish.
- Reader: the role that reads the guide and the name the product uses for that role.
- Surfaces: the web or app screens where the tasks happen. Write one guide per surface when the readers differ.
- Product name and accent color: take the color from the project's design tokens or theme; otherwise keep the default in `guide.css`.
- Language: the user's conversation language unless the user names another. When it is not Korean, translate every Korean string in the skeleton, including its labels, captions, and closing sentence, and set `<html lang>`.
- Output directory: `~/Downloads` unless the user names another.

## Gather facts

1. Take every label, button, message, and menu name verbatim from its source: i18n resource files, components, or the running screen. Never paraphrase a UI string.
2. Trace the behavior the reader will meet: required fields and validation messages, conditions that hide or disable controls, states and their transitions, and what changes after saving.
3. Resolve menu paths as the reader sees them. When menus come from server data, confirm them on a real screen or list them as confirmation items.
4. When the real behavior blocks a step, guide the reader through a path that works and report the gap to the user. Do not document a workaround that needs internal tools.
5. Keep a list of facts you could not verify. Report them instead of guessing them into the guide.

## Structure

Copy `assets/skeleton.html` (as `guide.html`) and `assets/guide.css` into a fresh working directory. Put captures in `img/` beside it. A short guide can open directly on the task page with its title and purpose. For a longer guide, use the relevant parts of the template in this order.

1. A cover identifies the product, purpose, reader, version, and date. Add contents when readers need to navigate between tasks. Each row's `data-page-of` points to a section ID. Remove the row when you omit that section.
2. Introduce concepts readers need before they start. Show a flow when order matters, explain unfamiliar terms, or collect rules that change a reader's choice. Use the number of entries the task requires.
3. When tasks span menus, show where to find them and which role performs them. Use part dividers when readers need to distinguish surfaces or phases.
4. Give each task page a title and a visible menu path. Place red numbered markers on the screen and match them to the numbered instructions beside it. Use 참고 for context and 주의 for a failure or irreversible action. Split a page when its screen or steps become hard to read.
5. Add an FAQ when readers have recurring questions with verified answers. A note next to the relevant step can cover a single question. If the guide needs a closing page, use it for the date, covered screens, and relevant follow-up guides.

The skeleton script adds footers and page numbers to light pages.

## Writing rules

- Write only what the reader needs to act. Leave out ticket numbers, code, branch or deploy references, decision history, internal URLs (use menu names), error code identifiers (use the on-screen message), permission internals the reader cannot change, and production notes such as "mockup" or "assumption".
- Use a polite declarative voice. In Korean, use 합니다체.
- Quote UI text verbatim in 「」, write buttons as **[label]**, and write menu paths as `A › B › C`.
- Address the reader by the product's own name for the role.
- Mark sample names, amounts, and counts as examples in a caption or on the closing page.

## Screens

- Prefer real captures. Ask the user to log in to the browser or simulator session; never enter credentials yourself.
- Do not save, submit, or delete anything only to get a capture. Fill forms and capture without saving unless the user approves the action on a non-production environment.
- Prefer screens and records containing only example data. Inspect each capture for personal data, credentials, and other sensitive content. Before adding a capture to the guide, remove the sensitive pixels or replace them with an opaque fill and export a flattened copy. Reopen that image file and verify the redaction. CSS cropping and overlays leave the original pixels available in the standalone HTML. Reference only the verified image file.
- Capture web screens at a 1440x900 viewport. If the capture tool can save only inside the workspace, save to a git-ignored path, move the files to the working directory, and delete the temporary folder.
- Place a capture with `.fit` (the whole image scaled to a width) or `.crop` (a window into a larger image, set with the image's `width`, `left`, and `top`). Place markers with `.num.pin` at percentage `left` and `top` of the container.
- Without captures, build mockups from the `guide.css` components with the real UI strings and caption them 예시 화면 (or its translation). Web: `.apanel`, `.atbl`, `.dlg`, `.fld`, `.btn`. Mobile: `.phone`, `.mcard`, `.mchip`, `.mbtn`, `.mtabs`, `.mrow`, `.sheet`, `.opt`.

## Render and verify

Run `scripts/render.sh <working-dir>/guide.html <output-dir> <file-name>`. It embeds local stylesheets, their imports, and images (including SVG fragment references) into `<file-name>.html`, prints `<file-name>.pdf` with headless Chrome, and writes review PNGs to a new temporary directory each successful run. It stages the outputs and checks Chrome, PDF metadata, fonts, and review rendering before replacing earlier files. It embeds the first Pretendard variable font it finds; set `GUIDE_FONT` to another variable font file when that does not fit the language.

Check every point before delivering:

1. `Pages` matches the intended page count and `Page size` is `960 x 540 pts`.
2. The intended font appears among the embedded fonts. If it is missing, the font did not load. If a system font appears beside it, a symbol the font lacks (such as ➔) fell back; replace that symbol.
3. Open every review PNG. Look for content clipped at the bottom (pages hide overflow), callouts overlapping the footer, markers off their targets, `?` in the contents, and leftover `{{` placeholders.
4. To check a marker precisely, render that region at 130 dpi with `pdftoppm -png -r 130 -f N -l N -x X -y Y -W W -H H`; CSS px = image px × 96 / 130.
5. Search `guide.html` for excluded content: ticket patterns, URLs, code identifiers, and error codes.

Common fixes: shrink a table with `table.t.tight` or split the page; let mockups size to their content instead of fixing `height`; prefix page-specific class names so they do not collide with `guide.css`.

## Deliver

- Name the files `<product>-<topic>-guide-<surface>` in the document language, for example `<제품>-<주제>-가이드-<화면>`.
- Hand over the PDF and the standalone HTML. The standalone HTML is also the source for later revisions: edit it and run `render.sh` on it again.
- Report the paths, the page count, which screens are captures and which are mockups, facts the user must confirm, and product gaps found while writing.

## Failure and side effects

- Stop and say what to install when Chrome or Chromium, python3, or poppler (`pdfinfo`, `pdffonts`, `pdftoppm`) is missing.
- Stop when a referenced image or stylesheet is missing; `render.sh` lists the missing files.
- Failed rendering or validation preserves earlier HTML and PDF files. If publication fails or is interrupted after publishing the HTML and before publishing the PDF, the script restores the earlier HTML. If restoration itself fails, it reports the retained backup path.
- Side effects: replaces the two output files after validation, leaves a temporary directory of review PNGs on success, and runs headless Chrome with an isolated profile that is deleted afterwards. Captures may need the user's login. Nothing is written to the project repository.
