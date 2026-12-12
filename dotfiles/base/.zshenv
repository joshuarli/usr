# zsh reads this file for every shell, including the non-interactive ones that apps and agent harnesses start outside ish.
. "${XDG_CONFIG_HOME:-$HOME/.config}/sh/config.sh"
if [ -r "$HOME/.zshenv.local" ]; then
    . "$HOME/.zshenv.local"
fi
