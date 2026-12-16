use smolrunners

proc main(...argv: List[Str]) [error] {
  assert smolrunners.vacant("_oahd                    441\njosh                     501\n")
  assert !smolrunners.vacant("_oahd 441\n_smolrunners             491\n")
  assert !smolrunners.vacant("unrelated\t490\njosh 501\n")
  assert smolrunners.vacant("_smolrunners2 1490\n")
}
