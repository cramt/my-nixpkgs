# The electron app half of t3code-fork. The derivation has two outputs, `out` the
# `t3` server/CLI and `desktop` the app; this gives the latter its own package
# so it can sit in home.packages with the right mainProgram.
{
  symlinkJoin,
  t3code-fork,
}:
symlinkJoin {
  name = "t3code-fork-desktop-${t3code-fork.version}";
  paths = [t3code-fork.desktop];
  meta = t3code-fork.meta // {mainProgram = "t3code-desktop";};
}
