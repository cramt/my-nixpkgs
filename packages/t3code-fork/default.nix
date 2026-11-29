# T3 Code built from Alex's fork (cramt/t3code, main): upstream plus the fork's
# features (FORK.md there). Same recipe as t3code, other sources; update.sh
# (shared with t3code) follows the branch head instead of nightly tags.
{
  lib,
  t3code,
}:
t3code.override {
  sources = lib.importJSON ./sources.json;
  deviceToolsDir = ./device-tools;
}
