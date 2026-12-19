##! Offline contract for the OMP signed-manifest parser. Signature and installer journeys need separate fixtures.
use sync_omp
use xsh_prepared as xp

const VERSION = "19.8.3"
const SOURCE = "can1357/oh-my-pi@15fa4caa8e0e0d6ac55de904a615846b316f1ab0"
const DIGEST = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const TARGET = "linux-musl-x86_64"
const NAME = "omp-linux-musl-x64"

let header = f"product omp\nversion {VERSION}\nchannel stable\nsource {SOURCE}\n"
let row = f"file {DIGEST} 123 {TARGET} {NAME}\n"
let manifest = header + row
let asset = sync_omp.manifest_asset(manifest, VERSION, SOURCE, TARGET, NAME)?
xp.same("digest", asset.sha256, DIGEST)?
xp.same_int("size", asset.size, 123)?
for invalid in [
  header,
  manifest + row,
  manifest + "version 19.8.3\n",
  manifest.replace("channel stable", with: "channel canary"),
  manifest.replace("version 19.8.3", with: "version 19.8.2"),
  manifest.replace(SOURCE, with: "can1357/oh-my-pi@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
  manifest.replace(TARGET, with: "linux-x86_64"),
  manifest.replace(NAME, with: "other"),
  manifest.replace(DIGEST, with: "not-a-digest"),
  manifest.replace(" 123 ", with: " 0 "),
  manifest.replace(" 123 ", with: " 536870913 "),
] {
  xp.expect(sync_omp.manifest_asset(invalid, VERSION, SOURCE, TARGET, NAME) is Err(_), f"accepted invalid manifest: {invalid}")?
}
print "OMP manifest contract passed"
