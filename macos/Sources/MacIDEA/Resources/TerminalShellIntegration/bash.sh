# Called once from the original scalar PROMPT_COMMAND, after native login rc.
if [[ $$ != "$MACIDEA_VENV_ROOT_PID" || ${BASH_SUBSHELL-0} != 0 || -n ${MACIDEA_VENV_DONE-} ]]; then
    return
fi
if [[ ${PROMPT_COMMAND-} != "$MACIDEA_VENV_EXPECTED_PROMPT" ]]; then
    MACIDEA_VENV_DONE=1
    builtin printf '\033]%s;1;%s;%s;configuration\007' "$MACIDEA_VENV_OSC" "$MACIDEA_VENV_NONCE" "$$"
    return
fi
if [[ $MACIDEA_VENV_PROMPT_SET = 1 ]]; then
    PROMPT_COMMAND="$MACIDEA_VENV_PROMPT"
else
    unset PROMPT_COMMAND
fi
builtin source "$MACIDEA_VENV_RESOURCES/activate.sh"
