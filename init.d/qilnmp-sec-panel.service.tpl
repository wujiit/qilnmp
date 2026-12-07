[Unit]
Description=QILNMP Security Web Panel Service
After=network.target fail2ban.service

[Service]
Type=simple
ExecStart=/usr/bin/env python3 @QILNMP_DIR@/tools/sec_panel/server.py --config @PANEL_CONF@
Restart=on-failure
RestartSec=3
NoNewPrivileges=false
PrivateTmp=true

[Install]
WantedBy=multi-user.target
