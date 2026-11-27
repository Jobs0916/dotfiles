# ~/.bashrc: executed by bash(1) for non-login shells.
# see /usr/share/doc/bash/examples/startup-files (in the package bash-doc)
# for examples

# If not running interactively, don't do anything
case $- in
    *i*) ;;
      *) return;;
esac

# don't put duplicate lines or lines starting with space in the history.
# See bash(1) for more options
HISTCONTROL=ignoreboth

# append to the history file, don't overwrite it
shopt -s histappend

# for setting history length see HISTSIZE and HISTFILESIZE in bash(1)
HISTSIZE=1000
HISTFILESIZE=2000

# check the window size after each command and, if necessary,
# update the values of LINES and COLUMNS.
shopt -s checkwinsize

# If set, the pattern "**" used in a pathname expansion context will
# match all files and zero or more directories and subdirectories.
#shopt -s globstar

# make less more friendly for non-text input files, see lesspipe(1)
[ -x /usr/bin/lesspipe ] && eval "$(SHELL=/bin/sh lesspipe)"

# set variable identifying the chroot you work in (used in the prompt below)
if [ -z "${debian_chroot:-}" ] && [ -r /etc/debian_chroot ]; then
    debian_chroot=$(cat /etc/debian_chroot)
fi

# set a fancy prompt (non-color, unless we know we "want" color)
case "$TERM" in
    xterm-color|*-256color) color_prompt=yes;;
esac

# uncomment for a colored prompt, if the terminal has the capability; turned
# off by default to not distract the user: the focus in a terminal window
# should be on the output of commands, not on the prompt
#force_color_prompt=yes

if [ -n "$force_color_prompt" ]; then
    if [ -x /usr/bin/tput ] && tput setaf 1 >&/dev/null; then
	# We have color support; assume it's compliant with Ecma-48
	# (ISO/IEC-6429). (Lack of such support is extremely rare, and such
	# a case would tend to support setf rather than setaf.)
	color_prompt=yes
    else
	color_prompt=
    fi
fi

if [ "$color_prompt" = yes ]; then
    PS1='${debian_chroot:+($debian_chroot)}\[\033[01;32m\]\u@\h\[\033[00m\]:\[\033[01;34m\]\w\[\033[00m\]\$ '
else
    PS1='${debian_chroot:+($debian_chroot)}\u@\h:\w\$ '
fi
unset color_prompt force_color_prompt

# If this is an xterm set the title to user@host:dir
case "$TERM" in
xterm*|rxvt*)
    PS1="\[\e]0;${debian_chroot:+($debian_chroot)}\u@\h: \w\a\]$PS1"
    ;;
*)
    ;;
esac

# enable color support of ls and also add handy aliases
if [ -x /usr/bin/dircolors ]; then
    test -r ~/.dircolors && eval "$(dircolors -b ~/.dircolors)" || eval "$(dircolors -b)"
    alias ls='ls --color=auto'
    #alias dir='dir --color=auto'
    #alias vdir='vdir --color=auto'

    alias grep='grep --color=auto'
    alias fgrep='fgrep --color=auto'
    alias egrep='egrep --color=auto'
fi

# colored GCC warnings and errors
#export GCC_COLORS='error=01;31:warning=01;35:note=01;36:caret=01;32:locus=01:quote=01'

# some more ls aliases
# alias ll='ls -alF'
# alias la='ls -A'
# alias l='ls -CF'

# Mis alias
alias cls="clear"

# eza alias
alias la='eza -1 -X --icons --group-directories-first -a'
alias ll='eza -l --icons -a'
alias lat='la -T --level=2'

# alias python
alias py="python3"
alias ipy="ipython"

#Aliases variados
alias j='just'
alias tx='tmux'
alias th="thunar"
alias tns='tmux new -s'
alias bashrc="nvim ~/.bashrc; cd -"
alias bat="batcat"
alias nvf='nvim $( ls | fzf )'
alias nv='nvim'

## Descomentar 1as lineas para descargar, sino se puede modificar el proyecto
# alias idwm="git clone https://github.com/bakkeby/dwm-flexipatch ~/dotfiles/suckless/dwmf"
# alias ist="git clone https://github.com/bakkeby/st-flexipatch ~/dotfiles/suckless/stf"
#
# alias cdwm="nvim ~/dotfiles/suckless/dwmf/config.h"
# alias mdwm="cd ~/dotfiles/suckless/dwmf; sudo make clean install; cd -"
#
# alias cst="nvim ~/dotfiles/suckless/stf/config.h"
# alias mst="cd ~/dotfiles/suckless/stf; sudo make clean install; cd -"

# Add an "alert" alias for long running commands.  Use like so:
#   sleep 10; alert
alias alert='notify-send --urgency=low -i "$([ $? = 0 ] && echo terminal || echo error)" "$(history|tail -n1|sed -e '\''s/^\s*[0-9]\+\s*//;s/[;&|]\s*alert$//'\'')"'

# Alias definitions.
# You may want to put all your additions into a separate file like
# ~/.bash_aliases, instead of adding them here directly.
# See /usr/share/doc/bash-doc/examples in the bash-doc package.

if [ -f ~/.bash_aliases ]; then
    . ~/.bash_aliases
fi

# enable programmable completion features (you don't need to enable
# this, if it's already enabled in /etc/bash.bashrc and /etc/profile
# sources /etc/bash.bashrc).
if ! shopt -oq posix; then
  if [ -f /usr/share/bash-completion/bash_completion ]; then
    . /usr/share/bash-completion/bash_completion
  elif [ -f /etc/bash_completion ]; then
    . /etc/bash_completion
  fi
fi

# xinput float 14
# xinput float 15

export PATH="$PATH:/opt/nvim/"
export PATH="$PATH:/home/dark/.local/bin"
export PATH="$PATH:/usr/bin/batcat"
export PATH="$PATH:/usr/bin/typst"
export PATH="$PATH:/home/dark/.nvm/versions/node/v22.15.0/bin/"
export PATH="$PATH:/usr/local/go/bin"
export PATH=$PATH:$(go env GOPATH)/bin
# export PATH=~/.cache/rebar3/bin:$PATH
alias docker-compose='docker compose'
alias lzd='lazydocker'


# Configuracion de Android
export ANDROID_HOME=$HOME/MyAndroidConfig/Sdk
export PATH=$PATH:$ANDROID_HOME/tools/allure/bin
export ANDROID_SDK_ROOT=$ANDROID_HOME
export PATH=$PATH:$ANDROID_HOME/platform-tools:$ANDROID_HOME/emulator:$ANDROID_HOME/cmdline-tools/latest/bin

eval "$(starship init bash)"
# [ -f ~/.fzf.bash ] && source ~/.fzf.bash
export FZF_DEFAULT_OPTS=" --border --info=inline --border --info=inline --prompt='> ' --cycle --preview 'if [ -d {} ]; then ls -la {}; else head -n 50 {}; fi' --preview-window='~3,border-double' --preview-label='🔍 Vista Previa' "

eval "$(zoxide init bash --cmd cd)"

export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && \. "$NVM_DIR/nvm.sh"  # This loads nvm
[ -s "$NVM_DIR/bash_completion" ] && \. "$NVM_DIR/bash_completion"  # This loads nvm bash_completion
. "$HOME/.cargo/env"

# . "$HOME/.local/bin/env"
export EDITOR=nvim
export VISUAL=nvim

export FPCDIR="/usr/share/fpcsrc"  # Ruta a las fuentes de FPC
export PP="/usr/bin/ppcx64"        # Ruta al compilador (para 64 bits)
export LAZARUSDIR="/usr/lib/lazarus/3.0/" 

#THIS MUST BE AT THE END OF THE FILE FOR SDKMAN TO WORK!!!
export SDKMAN_DIR="$HOME/.sdkman"
[[ -s "$HOME/.sdkman/bin/sdkman-init.sh" ]] && source "$HOME/.sdkman/bin/sdkman-init.sh"

