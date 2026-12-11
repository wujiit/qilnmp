# Managed by QILNMP security.sh. Changes may be overwritten.
[Definition]
actionstart = mkdir -p "@BAN_DIR@" && touch "@BAN_FILE@"
actionstop = true
actioncheck = test -f "@BAN_FILE@"
actionban = exec 9>"@BAN_FILE@.lock" && ( ! command -v flock >/dev/null 2>&1 || flock -w 10 9 ) && ( grep -Fxq "deny <ip>;" "@BAN_FILE@" || ( echo "deny <ip>;" >> "@BAN_FILE@" && ( @NGINX_TEST@ && @NGINX_RELOAD@ || ( sed -i "\|^deny <ip>;$|d" "@BAN_FILE@" && false ) ) ) )
actionunban = exec 9>"@BAN_FILE@.lock" && ( ! command -v flock >/dev/null 2>&1 || flock -w 10 9 ) && ( test -f "@BAN_FILE@" && grep -Fxq "deny <ip>;" "@BAN_FILE@" && sed -i "\|^deny <ip>;$|d" "@BAN_FILE@" && @NGINX_TEST@ && @NGINX_RELOAD@ || true )

[Init]
name = qilnmp-nginx-ban
