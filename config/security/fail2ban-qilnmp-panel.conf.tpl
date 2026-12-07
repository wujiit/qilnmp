[qilnmp-panel-auth]
enabled = @ENABLED@
filter = qilnmp-panel-auth
port = http,https,@PORT@
logpath = @LOGPATH@
backend = auto
findtime = 300
maxretry = 5
bantime = 3600
ignoreip = @IGNOREIP@
banaction = @BANACTION@
action = %(action_)s
