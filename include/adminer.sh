#!/bin/bash
# Author:  summer <iticu@qq.com>
# BLOG:  https://qiling.jingxialai.com
#
# Notes: QILNMP for CentOS/RedHat 7+ Debian 9+ and Ubuntu 16+
#
# Project home page:
#       https://qiling.jingxialai.com
#       https://github.com/wujiit/qilnmp
# Based on upstream OneinStack, maintained by QILNMP fork.

Install_Adminer() {
  pushd ${oneinstack_dir}/src > /dev/null
  local adminer_src=$(ls adminer*.php 2>/dev/null | head -1)

  if [ -z "${adminer_src}" ]; then
    echo "${CMSG}Downloading Adminer from official source...${CEND}"
    src_url=https://github.com/vrana/adminer/releases/download/v${adminer_ver:-6.3.1}/adminer-${adminer_ver:-6.3.1}.php
    src_url_backup=https://www.adminer.org/latest.php
    Download_src; unset src_url_backup
    adminer_src=$(ls adminer*.php 2>/dev/null | head -1)
  fi

  if [ -s "${adminer_src}" ]; then
    mkdir -p ${wwwroot_dir}/default
    /bin/cp -f "${adminer_src}" ${wwwroot_dir}/default/adminer.php
    chmod 644 ${wwwroot_dir}/default/adminer.php
    chown ${run_user}:${run_group} ${wwwroot_dir}/default/adminer.php 2>/dev/null || chown -R www:www ${wwwroot_dir}/default/adminer.php 2>/dev/null
    echo "${CSUCCESS}Adminer installed successfully! Web URL: http://${IPADDR}/adminer.php${CEND}"
  else
    echo "${CWARNING}Adminer file not found in src/, skip Adminer installation.${CEND}"
  fi
  popd > /dev/null
}

Uninstall_Adminer() {
  if [ -f "${wwwroot_dir}/default/adminer.php" ]; then
    rm -f ${wwwroot_dir}/default/adminer.php
    echo "${CMSG}Adminer uninstalled successfully!${CEND}"
  fi
}
