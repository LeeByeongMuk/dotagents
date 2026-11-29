# Score the subject and each prose paragraph independently so one cannot mask the other.
def matches_language:
  if $expected == "ko" then test("\\p{Hangul}")
  elif $expected == "en" then test("[A-Za-z]") and (test("\\p{Hangul}") | not)
  else error("unsupported expected language: \($expected)")
  end;

.message | split("\n") as $lines
| (($lines[0] // "") | sub("^revert: "; "") | sub("^[a-z]+(\\([^()]*\\))?!?: "; "")) as $subject
| [$lines[1:] | join("\n")
   | gsub("^This reverts commit [0-9a-fA-F]+\\.[ \\t]*"; "")
   | gsub("^BREAKING CHANGE: "; "\n\n")
   | splits("\n[ \\t]*\n")
   | select(test("\\S"))] as $paragraphs
| ($subject | matches_language) and all($paragraphs[]; matches_language)
