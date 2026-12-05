##! Drive sync_json_text from test_json_text.py: render a JSON file as `indent=2` or flat text, or remove or set one top-level member, as Python would.

use sync_json_text

let action = args[0]
let source = Path(args[1])
let ascii = args[2] == "ascii"
var found = sync_json_text.tokens(source.read_text()?)?
if action == "remove" {
  found = sync_json_text.remove_member(found, 0, args[3])
} else if action == "set" {
  found = sync_json_text.set_member(found, 0, args[3], sync_json_text.tokens(args[4])?)
}
let text = if action == "flat" { sync_json_text.render_flat(found, ascii)? } else { sync_json_text.render(found, ascii)? }
print $text
