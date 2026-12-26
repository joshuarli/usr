use prose_pointers as pointers

type Case = {text: Str, targets: List[Str]}

const cases: List[Case] = [
  {text: "For more details, see *IEEE1588-2019 section 7.5.2.2.2*.", targets: []},
  {text: "See IEEE 1588-2019 section 7.5.2.2.2.", targets: []},
  {text: "See IEEE1588-2019 section 7.5.2.2.2.2. Ordinary section 5 remains local.", targets: ["section 5"]},
  {text: "See section 7.5.2.2.2 in the local guide.", targets: ["section 7.5.2.2.2"]},
  {text: "See IEEE1588local section 4.", targets: ["section 4"]},
]

for item in cases {
  let findings = pointers.check("example.rs", [pointers.Comment(line: 1, text: item.text)], null)
  assert [finding.target for finding in findings] == item.targets
}
print "mdtool prose pointers passed"
