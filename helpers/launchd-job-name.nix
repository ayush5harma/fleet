# The file name of a launchd job's launcher, and so what Login Items calls the
# job: the declared name in the alphabet scripts/launchd-launchers.sh accepts
# (letters, digits, dot, dash and underscore, a letter or digit first). A name
# Nix allows and that script refuses would stop a switch halfway.
lib: name:
let
  clean = lib.stringAsChars (c: if builtins.match "[A-Za-z0-9._-]" c != null then c else "-") name;
in
if builtins.match "[A-Za-z0-9].*" clean != null then clean else "job-${clean}"
