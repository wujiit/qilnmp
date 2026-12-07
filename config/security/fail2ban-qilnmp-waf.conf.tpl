[qilnmp-nginx-waf]
enabled = @ENABLED@
filter = qilnmp-nginx-waf
port = http,https
logpath = @LOGPATH@
backend = auto
findtime = @FINDTIME@
maxretry = @MAXRETRY@
bantime = @BANTIME@
ignoreip = @IGNOREIP@
banaction = @BANACTION@
action = @ACTION@
