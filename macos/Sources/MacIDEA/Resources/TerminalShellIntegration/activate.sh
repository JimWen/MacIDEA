# Product-owned activation: never source a project's activate script or use
# environment values as executable shell text. No terminal stdin is consumed.
if [[ $$ != "$MACIDEA_VENV_ROOT_PID" || ${ZSH_SUBSHELL-0} != 0 || ${BASH_SUBSHELL-0} != 0 || -n ${MACIDEA_VENV_DONE-} ]]; then
    return
fi
MACIDEA_VENV_DONE=1
if [[ -n ${VIRTUAL_ENV-} || -n ${_OLD_VIRTUAL_PATH+x} || -n ${_OLD_VIRTUAL_PYTHONHOME+x} ]] || builtin typeset -f deactivate >/dev/null 2>&1 || builtin alias deactivate >/dev/null 2>&1; then
    builtin printf '\033]%s;1;%s;%s;existing\007' "$MACIDEA_VENV_OSC" "$MACIDEA_VENV_NONCE" "$$"
    return
fi
if [[ $MACIDEA_VENV_PATH = *:* || ! -d $MACIDEA_VENV_PATH || ! -f $MACIDEA_VENV_PATH/pyvenv.cfg ]] ||
   { [[ ! -f $MACIDEA_VENV_PATH/bin/python || ! -x $MACIDEA_VENV_PATH/bin/python ]] &&
     [[ ! -f $MACIDEA_VENV_PATH/bin/python3 || ! -x $MACIDEA_VENV_PATH/bin/python3 ]]; }; then
    builtin printf '\033]%s;1;%s;%s;missing\007' "$MACIDEA_VENV_OSC" "$MACIDEA_VENV_NONCE" "$$"
    return
fi
# A readonly assignment can abort shell startup. Inspect only declaration flags,
# never parse/evaluate the declaration value. Ordinary inherited exports work.
for _macidea_venv_name in PATH VIRTUAL_ENV PYTHONHOME; do
    _macidea_venv_declaration=$(builtin typeset -p "$_macidea_venv_name" 2>/dev/null)
    _macidea_venv_flags=${_macidea_venv_declaration#* }
    _macidea_venv_flags=${_macidea_venv_flags%% *}
    case $_macidea_venv_flags in
        -*r*)
            builtin printf '\033]%s;1;%s;%s;configuration\007' "$MACIDEA_VENV_OSC" "$MACIDEA_VENV_NONCE" "$$"
            unset _macidea_venv_name _macidea_venv_flags
            return ;;
    esac
    _macidea_venv_exported=0
    case ${_macidea_venv_declaration%% *} in export) _macidea_venv_exported=1 ;; esac
    case $_macidea_venv_flags in -*x*) _macidea_venv_exported=1 ;; esac
    case $_macidea_venv_name in
        PATH) _macidea_venv_path_exported=$_macidea_venv_exported ;;
        VIRTUAL_ENV) _macidea_venv_env_exported=$_macidea_venv_exported ;;
        PYTHONHOME) _macidea_venv_home_exported=$_macidea_venv_exported ;;
    esac
done
unset _macidea_venv_name _macidea_venv_flags _macidea_venv_declaration _macidea_venv_exported
_macidea_venv_path_set=${PATH+x}
_macidea_venv_path=${PATH-}
_macidea_venv_env_set=${VIRTUAL_ENV+x}
_macidea_venv_env=${VIRTUAL_ENV-}
_macidea_venv_home_set=${PYTHONHOME+x}
_macidea_venv_home=${PYTHONHOME-}
_macidea_venv_nonce=$MACIDEA_VENV_NONCE
_macidea_venv_pid=$$
_macidea_venv_osc=$MACIDEA_VENV_OSC
# Python's standard activate replaces deactivate before reading these snapshots.
# Publishing its conventional variables lets a later manual activation leave
# this environment first, instead of retaining its bin directory in PATH.
_OLD_VIRTUAL_PATH=${PATH-}
if [[ -n ${PYTHONHOME+x} ]]; then _OLD_VIRTUAL_PYTHONHOME=$PYTHONHOME; fi
VIRTUAL_ENV="$MACIDEA_VENV_PATH"
PATH="$VIRTUAL_ENV/bin${PATH+:$PATH}"
unset PYTHONHOME
export PATH VIRTUAL_ENV
builtin hash -r
# This function owns only the three variables changed above. It deliberately
# leaves PS1 and user shell initialization untouched.
deactivate () {
    if [[ -n $_macidea_venv_path_set ]]; then export PATH="$_macidea_venv_path"; else unset PATH; fi
    if [[ -n $_macidea_venv_env_set ]]; then export VIRTUAL_ENV="$_macidea_venv_env"; else unset VIRTUAL_ENV; fi
    if [[ -n $_macidea_venv_home_set ]]; then export PYTHONHOME="$_macidea_venv_home"; else unset PYTHONHOME; fi
    for _macidea_venv_name in PATH VIRTUAL_ENV PYTHONHOME; do
        case $_macidea_venv_name in
            PATH) [[ -n $_macidea_venv_path_set ]] || continue; _macidea_venv_exported=$_macidea_venv_path_exported ;;
            VIRTUAL_ENV) [[ -n $_macidea_venv_env_set ]] || continue; _macidea_venv_exported=$_macidea_venv_env_exported ;;
            PYTHONHOME) [[ -n $_macidea_venv_home_set ]] || continue; _macidea_venv_exported=$_macidea_venv_home_exported ;;
        esac
        if [[ $_macidea_venv_exported = 0 ]]; then
            if [[ -n ${ZSH_VERSION-} ]]; then
                builtin typeset -g +x "$_macidea_venv_name"
            else
                builtin export -n "$_macidea_venv_name"
            fi
        fi
    done
    builtin hash -r
    if [[ $$ = "$_macidea_venv_pid" && ${ZSH_SUBSHELL-0} = 0 && ${BASH_SUBSHELL-0} = 0 ]]; then
        builtin printf '\033]%s;1;%s;%s;deactivated\007' "$_macidea_venv_osc" "$_macidea_venv_nonce" "$$"
    fi
    unset _macidea_venv_path_set _macidea_venv_path _macidea_venv_env_set _macidea_venv_env _macidea_venv_home_set _macidea_venv_home
    unset _macidea_venv_nonce _macidea_venv_pid _macidea_venv_osc
    unset _macidea_venv_path_exported _macidea_venv_env_exported _macidea_venv_home_exported _macidea_venv_name _macidea_venv_exported
    unset _OLD_VIRTUAL_PATH _OLD_VIRTUAL_PYTHONHOME
    unset -f deactivate
}
builtin printf '\033]%s;1;%s;%s;activated\007' "$MACIDEA_VENV_OSC" "$MACIDEA_VENV_NONCE" "$$"
