# Managed by QILNMP security.sh. Changes may be overwritten.
[Definition]
actionstart = mkdir -p "@BAN_DIR@" && touch "@BAN_FILE@"
actionstop = : > "@BAN_FILE@" && @NGINX_TEST@ && @NGINX_RELOAD@ || true
actioncheck = test -f "@BAN_FILE@"
actionban = grep -Fxq "deny <ip>;" "@BAN_FILE@" || { echo "deny <ip>;" >> "@BAN_FILE@" && ( @NGINX_TEST@ && @NGINX_RELOAD@ || sed -i "\|^deny <ip>;$|d" "@BAN_FILE@" ); }
actionunban = test -f "@BAN_FILE@" && sed -i "\|^deny <ip>;$|d" "@BAN_FILE@" && @NGINX_TEST@ && @NGINX_RELOAD@ || true

[Init]
name = qilnmp-nginx-ban
