# macOS /etc/zprofile runs path_helper after .zshenv and moves the system directories ahead of these.
path=("$HOME/.local/lib/harness-shims" "$HOME/.local/bin" ${path:#($HOME/.local/bin|$HOME/.local/lib/harness-shims)})
export PATH
