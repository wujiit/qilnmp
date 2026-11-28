#!/bin/bash
# Author:  Alpha Eva <kaneawk AT gmail.com>
#
# Notes: QILNMP for CentOS/RedHat 7+ Debian 9+ and Ubuntu 16+
#
# Project home page:
#       https://oneinstack.com
#       https://github.com/oneinstack/oneinstack

checkDownload() {
  pushd ${oneinstack_dir}/src > /dev/null
  # icu
  if ! command -v icu-config >/dev/null 2>&1 || icu-config --version | grep '^3.' || [ "${Ubuntu_ver}" == "20" ]; then
    echo "Download icu..."
    src_url=${mirror_link}/src/icu4c-${icu4c_ver}-src.tgz
    src_url_backup=https://github.com/unicode-org/icu/releases/download/release-${icu4c_ver//_/-}/icu4c-${icu4c_ver}-src.tgz
    Download_src; unset src_url_backup
  fi

  # General system utils
  if [ "${with_old_openssl_flag}" == 'y' ]; then
    echo "Download openSSL..."
    # PHP 8.4+ requires OpenSSL >= 1.1.1, use openssl11_ver instead of openssl_ver
    if [[ ${php_option} =~ ^1[4-6]$ ]] || [[ "${mphp_ver}" =~ ^8[4-6]$ ]]; then
      src_url=${mirror_link}/src/openssl-${openssl11_ver}.tar.gz
      src_url_backup=https://github.com/openssl/openssl/releases/download/OpenSSL_${openssl11_ver//./_}/openssl-${openssl11_ver}.tar.gz
      Download_src; unset src_url_backup
    else
      src_url=${mirror_link}/src/openssl-${openssl_ver}.tar.gz
      src_url_backup=https://github.com/openssl/openssl/releases/download/OpenSSL_${openssl_ver//./_}/openssl-${openssl_ver}.tar.gz
      Download_src; unset src_url_backup
    fi
    echo "Download cacert.pem..."
    src_url=${mirror_link}/src/cacert.pem
    src_url_backup=https://curl.se/ca/cacert.pem
    Download_src; unset src_url_backup
  fi

  # openssl3 for web servers (nginx/tengine/openresty)
  if [[ ${nginx_option} =~ ^[1-3]$ ]]; then
      echo "Download openSSL3..."
      src_url=${mirror_link}/src/openssl-${openssl3_ver}.tar.gz
      src_url_backup=https://github.com/openssl/openssl/releases/download/openssl-${openssl3_ver}/openssl-${openssl3_ver}.tar.gz
      Download_src; unset src_url_backup
  fi

  # jemalloc
  if [[ ${nginx_option} =~ ^[1-3]$ ]] || [[ "${db_option}" =~ ^[1-9]$|^1[0-2]$|^1[5-6]$ ]]; then
    echo "Download jemalloc..."
    src_url=${mirror_link}/src/jemalloc-${jemalloc_ver}.tar.bz2
    src_url_backup=https://github.com/jemalloc/jemalloc/releases/download/${jemalloc_ver}/jemalloc-${jemalloc_ver}.tar.bz2
    Download_src; unset src_url_backup
  fi

  # pcre
  if [[ "${nginx_option}" =~ ^[1-3]$ ]] || [ "${apache_flag}" == 'y' ]; then
    echo "Download pcre..."
    src_url=${mirror_link}/src/pcre-${pcre_ver}.tar.gz
    src_url_backup=https://downloads.sourceforge.net/project/pcre/pcre/${pcre_ver}/pcre-${pcre_ver}.tar.gz
    Download_src; unset src_url_backup
  fi

  # nginx/tengine/openresty
  case "${nginx_option}" in
    1)
      echo "Download nginx..."
      src_url=${mirror_link}/src/nginx-${nginx_ver}.tar.gz
      src_url_backup=https://nginx.org/download/nginx-${nginx_ver}.tar.gz
      Download_src; unset src_url_backup
      ;;
    2)
      echo "Download tengine..."
      src_url=${mirror_link}/src/tengine-${tengine_ver}.tar.gz
      src_url_backup=https://tengine.taobao.org/download/tengine-${tengine_ver}.tar.gz
      Download_src; unset src_url_backup
      ;;
    3)
      echo "Download openresty..."
      src_url=${mirror_link}/src/openresty-${openresty_ver}.tar.gz
      src_url_backup=https://openresty.org/download/openresty-${openresty_ver}.tar.gz
      Download_src; unset src_url_backup
      ;;
  esac

  # if nginx_option=4 download caddy
  if [ "${nginx_option}" == '4' ]; then
    echo "Download caddy ${caddy_ver}"
    src_url=${mirror_link}/caddy/v${caddy_ver}/caddy-${caddy_ver}.tar.gz
    src_url_backup=https://github.com/caddyserver/caddy/releases/download/v${caddy_ver}/caddy_${caddy_ver}_linux_amd64.tar.gz
    Download_src; unset src_url_backup
  fi

  # caddy
  if [ "${caddy_flag}" == 'y' ]; then
    echo "Download caddy ${caddy_ver}"
    src_url=${mirror_link}/caddy/v${caddy_ver}/caddy-${caddy_ver}.tar.gz
    src_url_backup=https://github.com/caddyserver/caddy/releases/download/v${caddy_ver}/caddy_${caddy_ver}_linux_amd64.tar.gz
    Download_src; unset src_url_backup
  fi

  # apache
  if [ "${apache_flag}" == 'y' ]; then
    echo "Download apache 2.4..."
    src_url=http://archive.apache.org/dist/httpd/httpd-${apache_ver}.tar.gz && Download_src
    src_url=http://archive.apache.org/dist/apr/apr-${apr_ver}.tar.gz && Download_src
    src_url=http://archive.apache.org/dist/apr/apr-util-${apr_util_ver}.tar.gz && Download_src
    src_url=${mirror_link}/apache/httpd/nghttp2-${nghttp2_ver}.tar.gz
    src_url_backup=https://github.com/nghttp2/nghttp2/releases/download/v${nghttp2_ver}/nghttp2-${nghttp2_ver}.tar.gz
    Download_src; unset src_url_backup
  fi

  # tomcat
  case "${tomcat_option}" in
    1)
      echo "Download tomcat 10..."
      src_url=${mirror_link}/apache/tomcat/v${tomcat10_ver}/apache-tomcat-${tomcat10_ver}.tar.gz && Download_src
      ;;
    2)
      echo "Download tomcat 9..."
      src_url=${mirror_link}/apache/tomcat/v${tomcat9_ver}/apache-tomcat-${tomcat9_ver}.tar.gz && Download_src
      ;;
    3)
      echo "Download tomcat 8..."
      src_url=${mirror_link}/apache/tomcat/v${tomcat8_ver}/apache-tomcat-${tomcat8_ver}.tar.gz && Download_src
      ;;
    4)
      echo "Download tomcat 7..."
      src_url=${mirror_link}/apache/tomcat/v${tomcat7_ver}/apache-tomcat-${tomcat7_ver}.tar.gz && Download_src
      src_url=${mirror_link}/apache/tomcat/v${tomcat7_ver}/catalina-jmx-remote.jar && Download_src
      ;;
  esac

  # jdk apr
  if [[ "${jdk_option}"  =~ ^[1-2]$ ]]; then
    echo "Download apr..."
    src_url=http://archive.apache.org/dist/apr/apr-${apr_ver}.tar.gz && Download_src
  fi

  if [[ "${db_option}" =~ ^[1-9]$|^1[0-7]$ ]]; then
    if [[ "${db_option}" =~ ^[125679]$|^10$|^15$|^16$ ]] && [ "${dbinstallmethod}" == "2" ]; then
      [[ "${db_option}" =~ ^[2567]$|^10$|^16$ ]] && boost_ver=${boost_oldver}
      [[ "${db_option}" =~ ^9$ ]] && boost_ver=${boost_percona_ver}
      [[ "${db_option}" =~ ^1$|^15$ ]] && boost_ver=${boost_mysql90_ver:-${boost_ver}}
      echo "Download boost..."
      boostVersion2=$(echo ${boost_ver} | awk -F. '{print $1"_"$2"_"$3}')
      src_url=${mirror_link}/src/boost_${boostVersion2}.tar.gz
      src_url_backup=https://downloads.sourceforge.net/project/boost/boost/${boost_ver}/boost_${boostVersion2}.tar.gz
      Download_src; unset src_url_backup
    fi

    case "${db_option}" in
      1)
        # MySQL 8.0
        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download MySQL 8.0 binary package..."
          FILE_NAME=mysql-${mysql80_ver}-linux-glibc2.28-x86_64.tar.xz
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download MySQL 8.0 source package..."
          FILE_NAME=mysql-${mysql80_ver}.tar.gz
        fi
        src_url=${mirror_link}/src/${FILE_NAME}
        src_url_backup=https://downloads.mysql.com/archives/get/p/23/file/${FILE_NAME}
        Download_src; unset src_url_backup
        ;;
      2)
        # MySQL 5.7
        if [ "${OUTIP_STATE}"x == "China"x ]; then
          DOWN_ADDR_MYSQL=https://cdn.mysql.com/Downloads/MySQL-5.7
          DOWN_ADDR_MYSQL_BK=https://mirrors.aliyun.com/mysql/MySQL-5.7
          DOWN_ADDR_MYSQL_BK2=http://mirrors.tuna.tsinghua.edu.cn/mysql/downloads/MySQL-5.7
        else
          DOWN_ADDR_MYSQL=https://cdn.mysql.com/Downloads/MySQL-5.7
          DOWN_ADDR_MYSQL_BK=https://mirrors.dotsrc.org/mysql/Downloads/MySQL-5.7
        fi

        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download MySQL 5.7 binary package..."
          FILE_NAME=mysql-${mysql57_ver}-linux-glibc2.12-x86_64.tar.gz
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download MySQL 5.7 source package..."
          FILE_NAME=mysql-${mysql57_ver}.tar.gz
        fi
        # start download
        src_url=${DOWN_ADDR_MYSQL}/${FILE_NAME} && Download_src
        src_url=${DOWN_ADDR_MYSQL}/${FILE_NAME}.md5 && Download_src
        # verifying download
        MYSQL_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5)
        [ -z "${MYSQL_TAR_MD5}" ] && MYSQL_TAR_MD5=$(curl -s ${DOWN_ADDR_MYSQL_BK}/${FILE_NAME}.md5 | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${MYSQL_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_MYSQL_BK}/${FILE_NAME};sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${MYSQL_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
      3)
        # MySQL 5.6
        if [ "${OUTIP_STATE}"x == "China"x ]; then
          DOWN_ADDR_MYSQL=http://mirrors.aliyun.com/mysql/MySQL-5.6
          DOWN_ADDR_MYSQL_BK=http://mirrors.tuna.tsinghua.edu.cn/mysql/downloads/MySQL-5.6
          DOWN_ADDR_MYSQL_BK2=https://mirrors.aliyun.com/mysql/MySQL-5.6
        else
          DOWN_ADDR_MYSQL=https://cdn.mysql.com/Downloads/MySQL-5.6
          DOWN_ADDR_MYSQL_BK=https://mirrors.dotsrc.org/mysql/Downloads/MySQL-5.6
        fi

        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download MySQL 5.6 binary package..."
          FILE_NAME=mysql-${mysql56_ver}-linux-glibc2.12-x86_64.tar.gz
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download MySQL 5.6 source package..."
          FILE_NAME=mysql-${mysql56_ver}.tar.gz
        fi
        # start download
        src_url=${DOWN_ADDR_MYSQL}/${FILE_NAME} && Download_src
        src_url=${DOWN_ADDR_MYSQL}/${FILE_NAME}.md5 && Download_src
        # verifying download
        MYSQL_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5)
        [ -z "${MYSQL_TAR_MD5}" ] && MYSQL_TAR_MD5=$(curl -s ${DOWN_ADDR_MYSQL_BK}/${FILE_NAME}.md5 | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${MYSQL_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_MYSQL_BK}/${FILE_NAME};sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${MYSQL_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
      4)
        # MySQL 5.5
        if [ "${OUTIP_STATE}"x == "China"x ]; then
          DOWN_ADDR_MYSQL=http://mirrors.aliyun.com/mysql/MySQL-5.5
          DOWN_ADDR_MYSQL_BK=http://mirrors.tuna.tsinghua.edu.cn/mysql/downloads/MySQL-5.5
          DOWN_ADDR_MYSQL_BK2=https://mirrors.aliyun.com/mysql/MySQL-5.5
        else
          DOWN_ADDR_MYSQL=https://cdn.mysql.com/Downloads/MySQL-5.5
          DOWN_ADDR_MYSQL_BK=https://mirrors.dotsrc.org/mysql/Downloads/MySQL-5.5
        fi

        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download MySQL 5.5 binary package..."
          FILE_NAME=mysql-${mysql55_ver}-linux-glibc2.12-x86_64.tar.gz
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download MySQL 5.5 source package..."
          FILE_NAME=mysql-${mysql55_ver}.tar.gz
          src_url=${mirror_link}/src/mysql-5.5-fix-arm-client_plugin.patch && Download_src
        fi
        # start download
        src_url=${DOWN_ADDR_MYSQL}/${FILE_NAME} && Download_src
        src_url=${DOWN_ADDR_MYSQL}/${FILE_NAME}.md5 && Download_src
        # verifying download
        MYSQL_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5)
        [ -z "${MYSQL_TAR_MD5}" ] && MYSQL_TAR_MD5=$(curl -s ${DOWN_ADDR_MYSQL_BK}/${FILE_NAME}.md5 | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${MYSQL_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_MYSQL_BK}/${FILE_NAME};sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${MYSQL_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
      5|6|7|8|16)
	case "${db_option}" in
          5)
            local detected_ver=""
            if [ "${dbinstallmethod}" == '1' ]; then
              detected_ver=$(ls mariadb-10.11.*-linux-systemd-x86_64.tar.gz 2>/dev/null | sort -V | tail -1 | sed -E 's/.*mariadb-(10\.11\.[0-9]+)-linux-systemd-x86_64\.tar\.gz$/\1/')
            elif [ "${dbinstallmethod}" == '2' ]; then
              detected_ver=$(ls mariadb-10.11.*.tar.gz 2>/dev/null | grep -v 'linux-systemd' | sort -V | tail -1 | sed -E 's/.*mariadb-(10\.11\.[0-9]+)\.tar\.gz$/\1/')
            fi
            if [ -n "${detected_ver}" ]; then
              mariadb1011_ver="${detected_ver}"
              echo "${CMSG}Detected local MariaDB 10.11 package in src/: mariadb-${mariadb1011_ver}${CEND}"
            fi
            mariadb_ver=${mariadb1011_ver}
	    ;;
          16)
            local detected_ver=""
            if [ "${dbinstallmethod}" == '1' ]; then
              detected_ver=$(ls mariadb-11.4.*-linux-systemd-x86_64.tar.gz 2>/dev/null | sort -V | tail -1 | sed -E 's/.*mariadb-(11\.4\.[0-9]+)-linux-systemd-x86_64\.tar\.gz$/\1/')
            elif [ "${dbinstallmethod}" == '2' ]; then
              detected_ver=$(ls mariadb-11.4.*.tar.gz 2>/dev/null | grep -v 'linux-systemd' | sort -V | tail -1 | sed -E 's/.*mariadb-(11\.4\.[0-9]+)\.tar\.gz$/\1/')
            fi
            if [ -n "${detected_ver}" ]; then
              mariadb114_ver="${detected_ver}"
              echo "${CMSG}Detected local MariaDB 11.4 package in src/: mariadb-${mariadb114_ver}${CEND}"
            fi
            mariadb_ver=${mariadb114_ver}
	    ;;
          6)
            mariadb_ver=${mariadb105_ver}
	    ;;
          7)
            mariadb_ver=${mariadb104_ver}
	    ;;
          8)
            mariadb_ver=${mariadb55_ver}
	    ;;
        esac

        if [ "${dbinstallmethod}" == '1' ]; then
          FILE_NAME=mariadb-${mariadb_ver}-linux-systemd-x86_64.tar.gz
	  FILE_TYPE=bintar-linux-systemd-x86_64
        elif [ "${dbinstallmethod}" == '2' ]; then
          FILE_NAME=mariadb-${mariadb_ver}.tar.gz
	  FILE_TYPE=source
        fi

        if [ "${OUTIP_STATE}"x == "China"x ]; then
          DOWN_ADDR_MARIADB=${mirror_link}/src/mariadb/mariadb-${mariadb_ver}/${FILE_TYPE}
          DOWN_ADDR_MARIADB_BK=http://mirrors.ustc.edu.cn/mariadb/mariadb-${mariadb_ver}/${FILE_TYPE}
        else
          DOWN_ADDR_MARIADB=${mirror_link}/src/mariadb/mariadb-${mariadb_ver}/${FILE_TYPE}
          DOWN_ADDR_MARIADB_BK=https://archive.mariadb.org/mariadb-${mariadb_ver}/${FILE_TYPE}
        fi

        if [ "${db_option}" == '8' ]; then
          DOWN_ADDR_MARIADB=https://archive.mariadb.org/mariadb-${mariadb_ver}/${FILE_TYPE}
          DOWN_ADDR_MARIADB_BK=${DOWN_ADDR_MARIADB}
        fi

        echo "Download MariaDB ${FILE_NAME} package..."
        src_url=${DOWN_ADDR_MARIADB}/${FILE_NAME}
        src_url_backup=${DOWN_ADDR_MARIADB_BK}/${FILE_NAME}
        Download_src
        unset src_url_backup

        wget --tries=3 -c --no-check-certificate ${DOWN_ADDR_MARIADB}/md5sums.txt -O ${FILE_NAME}.md5 2>/dev/null
        MARAIDB_TAR_MD5=$(awk -v f="${FILE_NAME}" '($2==f || $2=="./"f || $2=="*"f){print $1}' ${FILE_NAME}.md5 2>/dev/null)
        [ -z "${MARAIDB_TAR_MD5}" ] && MARAIDB_TAR_MD5=$(curl -fsSL -m 8 "${DOWN_ADDR_MARIADB_BK}/md5sums.txt" 2>/dev/null | awk -v f="${FILE_NAME}" '($2==f || $2=="./"f || $2=="*"f){print $1}')
        tryDlCount=0
        while [ -n "${MARAIDB_TAR_MD5}" ] && [ "$(md5sum ${FILE_NAME} 2>/dev/null | awk '{print $1}')" != "${MARAIDB_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_MARIADB_BK}/${FILE_NAME};sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} 2>/dev/null | awk '{print $1}')" == "${MARAIDB_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ -n "${MARAIDB_TAR_MD5}" ] && [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        rm -f ${FILE_NAME}.md5
        ;;
      9)
        # Percona 8.0
        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download Percona 8.0 binary package..."
          FILE_NAME=Percona-Server-${percona80_ver}-Linux.x86_64.glibc2.28.tar.gz
          DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-8.0/Percona-Server-${percona80_ver}/binary/tarball
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download Percona 8.0 source package..."
          FILE_NAME=percona-server-${percona80_ver}.tar.gz
          if [ "${OUTIP_STATE}"x == "China"x ]; then
            DOWN_ADDR_PERCONA=${mirror_link}/src
          else
            DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-8.0/Percona-Server-${percona80_ver}/source/tarball
          fi
        fi
        # start download
        src_url=${DOWN_ADDR_PERCONA}/${FILE_NAME} && Download_src
        src_url=${mirror_link}/src/${FILE_NAME}.md5sum && Download_src
        # verifying download
        PERCONA_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5sum)
        [ -z "${PERCONA_TAR_MD5}" ] && PERCONA_TAR_MD5=$(curl -s ${mirror_link}/src/${FILE_NAME}.md5sum | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${PERCONA_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_PERCONA}/${FILE_NAME}; sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${PERCONA_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
      10)
        # Precona 5.7
        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download Percona 5.7 binary package..."
          FILE_NAME=Percona-Server-${percona57_ver}-Linux.x86_64.glibc2.17.tar.gz
          DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-5.7/Percona-Server-${percona57_ver}/binary/tarball
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download Percona 5.7 source package..."
          FILE_NAME=percona-server-${percona57_ver}.tar.gz
          if [ "${OUTIP_STATE}"x == "China"x ]; then
            DOWN_ADDR_PERCONA=${mirror_link}/src
          else
            DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-5.7/Percona-Server-${percona57_ver}/source/tarball
          fi
        fi
        # start download
        src_url=${DOWN_ADDR_PERCONA}/${FILE_NAME} && Download_src
        src_url=${mirror_link}/src/${FILE_NAME}.md5sum && Download_src
        # verifying download
        PERCONA_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5sum)
        [ -z "${PERCONA_TAR_MD5}" ] && PERCONA_TAR_MD5=$(curl -s ${mirror_link}/src/${FILE_NAME}.md5sum | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${PERCONA_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_PERCONA}/${FILE_NAME}; sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${PERCONA_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
      11)
        # Precona 5.6
        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download Percona 5.6 binary package..."
          perconaVerStr1=$(echo ${percona56_ver} | sed "s@-@-rel@")
          FILE_NAME=Percona-Server-${perconaVerStr1}-Linux.x86_64.${sslLibVer}.tar.gz
          DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-5.6/Percona-Server-${percona56_ver}/binary/tarball
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download Percona 5.6 source package..."
          FILE_NAME=percona-server-${percona56_ver}.tar.gz
          if [ "${OUTIP_STATE}"x == "China"x ]; then
            DOWN_ADDR_PERCONA=${mirror_link}/src
          else
            DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-5.6/Percona-Server-${percona56_ver}/source/tarball
          fi
        fi
        # start download
        src_url=${DOWN_ADDR_PERCONA}/${FILE_NAME} && Download_src
        src_url=${mirror_link}/src/${FILE_NAME}.md5sum && Download_src
        # verifying download
        PERCONA_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5sum)
        [ -z "${PERCONA_TAR_MD5}" ] && PERCONA_TAR_MD5=$(curl -s ${mirror_link}/src/${FILE_NAME}.md5sum | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${PERCONA_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_PERCONA}/${FILE_NAME}; sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${PERCONA_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
      12)
        # Percona 5.5
        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download Percona 5.5 binary package..."
          perconaVerStr1=$(echo ${percona55_ver} | sed "s@-@-rel@")
          FILE_NAME=Percona-Server-${perconaVerStr1}-Linux.x86_64.${sslLibVer}.tar.gz
          DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-5.5/Percona-Server-${percona55_ver}/binary/tarball
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download Percona 5.5 source package..."
          FILE_NAME=percona-server-${percona55_ver}.tar.gz
          if [ "${OUTIP_STATE}"x == "China"x ]; then
            DOWN_ADDR_PERCONA=${mirror_link}/src
          else
            DOWN_ADDR_PERCONA=https://downloads.percona.com/downloads/Percona-Server-5.5/Percona-Server-${percona55_ver}/source/tarball
          fi
        fi
        # start download
        src_url=${DOWN_ADDR_PERCONA}/${FILE_NAME} && Download_src
        src_url=${mirror_link}/src/${FILE_NAME}.md5sum && Download_src
        # verifying download
        PERCONA_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5sum)
        [ -z "${PERCONA_TAR_MD5}" ] && PERCONA_TAR_MD5=$(curl -s ${mirror_link}/src/${FILE_NAME}.md5sum | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${PERCONA_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_PERCONA}/${FILE_NAME}; sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${PERCONA_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
      15)
        # MySQL 9.0
        if [ "${dbinstallmethod}" == '1' ]; then
          echo "Download MySQL 9.0 binary package..."
          FILE_NAME=mysql-${mysql90_ver}-linux-glibc2.28-x86_64.tar.xz
        elif [ "${dbinstallmethod}" == '2' ]; then
          echo "Download MySQL 9.0 source package..."
          FILE_NAME=mysql-${mysql90_ver}.tar.gz
        fi
        src_url=${mirror_link}/src/${FILE_NAME}
        src_url_backup=https://downloads.mysql.com/archives/get/p/23/file/${FILE_NAME}
        Download_src; unset src_url_backup
        ;;
      13|17)
        if [ "${db_option}" == '13' ]; then
          local detected_ver=$(ls postgresql-18.*.tar.gz 2>/dev/null | sort -V | tail -1 | sed -E 's/.*postgresql-(18\.[0-9]+)\.tar\.gz$/\1/')
          pgsql_ver=${detected_ver:-${pgsql18_ver:-18.7}}
        elif [ "${db_option}" == '17' ]; then
          local detected_ver=$(ls postgresql-19.*.tar.gz 2>/dev/null | sort -V | tail -1 | sed -E 's/.*postgresql-(19\.[0-9]+)\.tar\.gz$/\1/')
          pgsql_ver=${detected_ver:-${pgsql19_ver:-19.0}}
        fi
        FILE_NAME=postgresql-${pgsql_ver}.tar.gz
        if [ -s "${FILE_NAME}" ] && Check_download_file "${FILE_NAME}"; then
          echo "[${CMSG}${FILE_NAME}${CEND}] found in local src directory"
        else
          echo "Download PostgreSQL-${pgsql_ver} source package..."
          if [ "${OUTIP_STATE}"x == "China"x ]; then
            src_url=https://mirrors.tuna.tsinghua.edu.cn/postgresql/source/v${pgsql_ver}/${FILE_NAME}
            src_url_backup=https://ftp.postgresql.org/pub/source/v${pgsql_ver}/${FILE_NAME}
          else
            src_url=https://ftp.postgresql.org/pub/source/v${pgsql_ver}/${FILE_NAME}
            src_url_backup=https://mirrors.tuna.tsinghua.edu.cn/postgresql/source/v${pgsql_ver}/${FILE_NAME}
          fi
          Download_src
          unset src_url_backup
        fi
        ;;
      14)
        # MongoDB
        echo "Download MongoDB binary package..."
        FILE_NAME=mongodb-linux-x86_64-${mongodb_ver}.tgz
        if [ "${OUTIP_STATE}"x == "China"x ]; then
          DOWN_ADDR_MongoDB=${mirror_link}/src
        else
          DOWN_ADDR_MongoDB=https://fastdl.mongodb.org/linux
        fi
        src_url=${DOWN_ADDR_MongoDB}/${FILE_NAME} && Download_src
        src_url=${DOWN_ADDR_MongoDB}/${FILE_NAME}.md5 && Download_src
        MongoDB_TAR_MD5=$(awk '{print $1}' ${FILE_NAME}.md5)
        [ -z "${MongoDB_TAR_MD5}" ] && MongoDB_TAR_MD5=$(curl -s ${DOWN_ADDR_MongoDB}/${FILE_NAME}.md5 | grep ${FILE_NAME} | awk '{print $1}')
        tryDlCount=0
        while [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" != "${MongoDB_TAR_MD5}" ]; do
          wget -c --no-check-certificate ${DOWN_ADDR_MongoDB}/${FILE_NAME};sleep 1
          let "tryDlCount++"
          [ "$(md5sum ${FILE_NAME} | awk '{print $1}')" == "${MongoDB_TAR_MD5}" -o "${tryDlCount}" == '6' ] && break || continue
        done
        if [ "${tryDlCount}" == '6' ]; then
          echo "${CFAILURE}${FILE_NAME} download failed, Please contact the author! ${CEND}"
          kill -9 $$; exit 1;
        fi
        ;;
    esac
  fi

  # PHP (Supported: 8.4 ~ 8.6)
  if [[ "${php_option}" =~ ^1[2-6]$ ]] || [[ "${mphp_ver}" =~ ^8[2-6]$ ]]; then
    echo "PHP common..."
    src_url=${mirror_link}/src/libiconv-${libiconv_ver}.tar.gz
    src_url_backup=https://ftp.gnu.org/pub/gnu/libiconv/libiconv-${libiconv_ver}.tar.gz
    Download_src; unset src_url_backup

    src_url=${mirror_link}/src/curl-${curl_ver}.tar.gz
    src_url_backup=https://curl.se/download/curl-${curl_ver}.tar.gz
    Download_src; unset src_url_backup

    src_url=${mirror_link}/src/mhash-${mhash_ver}.tar.gz
    src_url_backup=https://downloads.sourceforge.net/project/mhash/mhash/${mhash_ver}/mhash-${mhash_ver}.tar.gz
    Download_src; unset src_url_backup

    src_url=${mirror_link}/src/freetype-${freetype_ver}.tar.gz
    src_url_backup=https://downloads.sourceforge.net/project/freetype/freetype2/${freetype_ver}/freetype-${freetype_ver}.tar.gz
    Download_src; unset src_url_backup

    # Shared modern PHP dependencies
    src_url=${mirror_link}/src/argon2-${argon2_ver}.tar.gz
    src_url_backup=https://github.com/P-H-C/phc-winner-argon2/archive/refs/tags/${argon2_ver}.tar.gz
    Download_src; unset src_url_backup

    src_url=${mirror_link}/src/libsodium-${libsodium_up_ver}.tar.gz
    src_url_backup=https://download.libsodium.org/libsodium/releases/libsodium-${libsodium_up_ver}.tar.gz
    Download_src; unset src_url_backup

    src_url=${mirror_link}/src/libzip-${libzip_ver}.tar.gz
    src_url_backup=https://libzip.org/download/libzip-${libzip_ver}.tar.gz
    Download_src; unset src_url_backup

    src_url=${mirror_link}/src/libxml2-${libxml2_ver}.tar.xz
    src_url_backup=https://download.gnome.org/sources/libxml2/$(echo ${libxml2_ver} | awk -F. '{print $1"."$2}')/libxml2-${libxml2_ver}.tar.xz
    Download_src; unset src_url_backup

    src_url=${mirror_link}/src/zlib-${zlib_ver}.tar.gz
    src_url_backup=https://zlib.net/zlib-${zlib_ver}.tar.gz
    Download_src; unset src_url_backup

    if [ "${php_option}" == '14' ] || [ "${mphp_ver}" == '84' ]; then
      src_url=${mirror_link}/src/php-${php84_ver}.tar.gz
      src_url_backup=https://www.php.net/distributions/php-${php84_ver}.tar.gz
      Download_src; unset src_url_backup
    elif [ "${php_option}" == '15' ] || [ "${mphp_ver}" == '85' ]; then
      src_url=${mirror_link}/src/php-${php85_ver}.tar.gz
      src_url_backup=https://www.php.net/distributions/php-${php85_ver}.tar.gz
      Download_src; unset src_url_backup
    elif [ "${php_option}" == '16' ] || [ "${mphp_ver}" == '86' ]; then
      src_url=${mirror_link}/src/php-${php86_ver}.tar.gz
      src_url_backup=https://www.php.net/distributions/php-${php86_ver}.tar.gz
      Download_src; unset src_url_backup
    fi
  fi

  # PHP APCu
  if [ "${phpcache_option}" == '2' ]; then
    echo "Download apcu..."
    src_url=${mirror_link}/src/apcu-${apcu_ver}.tgz
    src_url_backup=https://pecl.php.net/get/apcu-${apcu_ver}.tgz
    Download_src; unset src_url_backup
  fi

  # ioncube
  if [ "${pecl_ioncube}" == '1' ]; then
    echo "Download ioncube..."
    src_url=https://downloads.ioncube.com/loader_downloads/ioncube_loaders_lin_${SYS_ARCH_i}.tar.gz && Download_src
  fi

  # SourceGuardian
  if [ "${pecl_sourceguardian}" == '1' ]; then
    echo "Download SourceGuardian..."
    src_url=${mirror_link}/src/loaders.linux-${ARCH}.tar.gz && Download_src
  fi

  # imageMagick
  if [ "${pecl_imagick}" == '1' ]; then
    echo "Download ImageMagick..."
    src_url=${mirror_link}/src/ImageMagick-${imagemagick_ver}.tar.gz
    src_url_backup=https://imagemagick.org/archive/ImageMagick-${imagemagick_ver}.tar.gz
    Download_src; unset src_url_backup
    echo "Download imagick..."
    if [[ "${php_option}" =~ ^1$ ]]; then
      src_url=${mirror_link}/src/imagick-${imagick_oldver}.tgz
      src_url_backup=https://pecl.php.net/get/imagick-${imagick_oldver}.tgz
      Download_src; unset src_url_backup
    else
      src_url=${mirror_link}/src/imagick-${imagick_ver}.tgz
      src_url_backup=https://pecl.php.net/get/imagick-${imagick_ver}.tgz
      Download_src; unset src_url_backup
    fi
  fi

  # graphicsmagick
  if [ "${pecl_gmagick}" == '1' ]; then
    echo "Download graphicsmagick..."
    src_url=${mirror_link}/src/GraphicsMagick-${graphicsmagick_ver}.tar.gz
    src_url_backup=https://downloads.sourceforge.net/project/graphicsmagick/graphicsmagick/${graphicsmagick_ver}/GraphicsMagick-${graphicsmagick_ver}.tar.gz
    Download_src; unset src_url_backup
    if [[ "${php_option}" =~ ^[1-4]$ ]]; then
      echo "Download gmagick for php..."
      src_url=${mirror_link}/src/gmagick-${gmagick_oldver}.tgz
      src_url_backup=https://pecl.php.net/get/gmagick-${gmagick_oldver}.tgz
      Download_src; unset src_url_backup
    else
      echo "Download gmagick for php 7.x..."
      src_url=${mirror_link}/src/gmagick-${gmagick_ver}.tgz
      src_url_backup=https://pecl.php.net/get/gmagick-${gmagick_ver}.tgz
      Download_src; unset src_url_backup
    fi
  fi

  # redis-server
  if [ "${redis_flag}" == 'y' ]; then
    echo "Download redis-server..."
    src_url=${mirror_link}/src/redis-${redis_ver}.tar.gz
    src_url_backup=http://download.redis.io/releases/redis-${redis_ver}.tar.gz
    Download_src; unset src_url_backup
  fi

  # pecl_redis
  if [ "${pecl_redis}" == '1' ]; then
    echo "Download pecl_redis..."
    src_url=${mirror_link}/src/redis-${pecl_redis_ver}.tgz
    src_url_backup=https://pecl.php.net/get/redis-${pecl_redis_ver}.tgz
    Download_src; unset src_url_backup
  fi

  # memcached-server
  if [ "${memcached_flag}" == 'y' ]; then
    echo "Download memcached-server..."
    src_url=${mirror_link}/src/memcached-${memcached_ver}.tar.gz
    src_url_backup=http://www.memcached.org/files/memcached-${memcached_ver}.tar.gz
    Download_src; unset src_url_backup
  fi

  # pecl_memcached
  if [ "${pecl_memcached}" == '1' ]; then
    echo "Download libmemcached..."
    src_url=https://launchpad.net/libmemcached/1.0/${libmemcached_ver}/+download/libmemcached-${libmemcached_ver}.tar.gz && Download_src
    echo "Download pecl_memcached..."
    src_url=${mirror_link}/src/memcached-${pecl_memcached_ver}.tgz
    src_url_backup=https://pecl.php.net/get/memcached-${pecl_memcached_ver}.tgz
    Download_src; unset src_url_backup
  fi

  # pecl_memcache
  if [ "${pecl_memcache}" == '1' ]; then
    echo "Download pecl_memcache..."
    src_url=${mirror_link}/src/memcache-${pecl_memcache_ver}.tgz
    src_url_backup=https://pecl.php.net/get/memcache-${pecl_memcache_ver}.tgz
    Download_src; unset src_url_backup
  fi

  # pecl_mongodb
  if [ "${pecl_mongodb}" == '1' ]; then
    echo "Download pecl mongodb for php..."
    src_url=${mirror_link}/src/mongodb-${pecl_mongodb_ver}.tgz
    src_url_backup=https://pecl.php.net/get/mongodb-${pecl_mongodb_ver}.tgz
    Download_src; unset src_url_backup
  fi

  # pureftpd
  if [ "${pureftpd_flag}" == 'y' ]; then
    echo "Download pureftpd..."
    src_url=${mirror_link}/src/pure-ftpd-${pureftpd_ver}.tar.gz
    src_url_backup=https://download.pureftpd.org/pub/pure-ftpd/releases/pure-ftpd-${pureftpd_ver}.tar.gz
    Download_src; unset src_url_backup
  fi

  # phpMyAdmin
  if [ "${phpmyadmin_flag}" == 'y' ]; then
    echo "Download phpMyAdmin..."
    FILE_NAME=phpMyAdmin-${phpmyadmin_ver}-all-languages.tar.gz
    src_url=${mirror_link}/src/${FILE_NAME}
    src_url_backup=https://files.phpmyadmin.net/phpMyAdmin/${phpmyadmin_ver}/${FILE_NAME}
    Download_src; unset src_url_backup
  fi

  popd > /dev/null
}
