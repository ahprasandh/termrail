# TermRail shell hook: tells the rail each tab's folder and running command the moment they
# change, so TermRail never has to poll with ps/lsof.
#
# Add to ~/.zshrc:
#   source ~/workspace/personal/termrail/shell/termrail.zsh
#
# Writes one tiny file per tab: ~/.termrail/tabs/<tty>  (busy|idle <TAB> folder <TAB> command)
# Uses only zsh builtins: no extra processes per prompt.

[[ -o interactive && "$TERM_PROGRAM" == "Apple_Terminal" && -n "$TTY" ]] || return 0

typeset -g _termrail_file="$HOME/.termrail/tabs/${TTY:t}"
[[ -d "${_termrail_file:h}" ]] || mkdir -p "${_termrail_file:h}"

_termrail_write() {
  # $1 = busy|idle, $2 = command line (tabs/newlines flattened, trimmed to 200 chars)
  local cmd="${${2//$'\t'/ }//$'\n'/ }"
  print -r -- "$1"$'\t'"$PWD"$'\t'"${cmd[1,200]}" >| "$_termrail_file" 2>/dev/null
}
_termrail_precmd()  { _termrail_write idle "" }
_termrail_preexec() { _termrail_write busy "$1" }
_termrail_exit()    { rm -f -- "$_termrail_file" 2>/dev/null }

autoload -Uz add-zsh-hook
add-zsh-hook precmd  _termrail_precmd
add-zsh-hook preexec _termrail_preexec
add-zsh-hook zshexit _termrail_exit
_termrail_precmd
