#!/bin/bash
# Author:  yeho <lj2007331 AT gmail.com>
# BLOG:  https://linuxeye.com
#
# Notes: QILNMP for CentOS/RedHat 7+ Debian 9+ and Ubuntu 16+
#
# Project home page:
#       https://oneinstack.com
#       https://github.com/oneinstack/oneinstack
#
# Fork Maintainer:
#       summer <iticu@qq.com>
#       https://qiling.jingxialai.com
#       https://github.com/wujiit/qilnmp
# Based on upstream OneinStack, maintained by QILNMP fork.

Install_PostgreSQL() {
  [ -z "${pgsql_ver}" ] && pgsql_ver=${pgsql18_ver:-18.7}
  echo "${CMSG}Installing PostgreSQL-${pgsql_ver} and build dependencies...${CEND}"

  if [ "${PM}" == 'apt-get' ]; then
    apt-get -y install flex bison libsystemd-dev libicu-dev libreadline-dev libssl-dev zlib1g-dev libxml2-dev libxslt1-dev pkg-config make gcc > /dev/null 2>&1
  elif [ "${PM}" == 'yum' ]; then
    yum -y install flex bison systemd-devel libicu-devel readline-devel openssl-devel zlib-devel libxml2-devel libxslt-devel pkgconfig make gcc > /dev/null 2>&1
  fi

  if ! command -v flex >/dev/null 2>&1; then
    echo "${CWARNING}flex not found, attempting to install flex...${CEND}"
    if [ "${PM}" == 'yum' ]; then
      yum -y install flex
    elif [ "${PM}" == 'apt-get' ]; then
      apt-get -y install flex
    fi
  fi

  if ! command -v flex >/dev/null 2>&1; then
    echo "${CFAILURE}Error: 'flex' is required to compile PostgreSQL, but could not be installed automatically.${CEND}"
    echo "${CWARNING}Please run 'yum -y install flex' (or 'dnf -y install flex') manually and re-run.${CEND}"
    kill -9 $$; exit 1
  fi

  if ! command -v bison >/dev/null 2>&1; then
    echo "${CWARNING}bison not found, attempting to install bison...${CEND}"
    if [ "${PM}" == 'yum' ]; then
      yum -y install bison
    elif [ "${PM}" == 'apt-get' ]; then
      apt-get -y install bison
    fi
  fi

  if ! command -v bison >/dev/null 2>&1; then
    echo "${CFAILURE}Error: 'bison' is required to compile PostgreSQL, but could not be installed automatically.${CEND}"
    echo "${CWARNING}Please run 'yum -y install bison' (or 'dnf -y install bison') manually and re-run.${CEND}"
    kill -9 $$; exit 1
  fi

  pushd ${oneinstack_dir}/src > /dev/null
  id -u postgres >/dev/null 2>&1
  [ $? -ne 0 ] && useradd -d ${pgsql_install_dir} -s /bin/bash postgres
  mkdir -p ${pgsql_data_dir}
  chown -R postgres:postgres ${pgsql_data_dir}

  [ -d "postgresql-${pgsql_ver}" ] && rm -rf "postgresql-${pgsql_ver}"
  tar xzf postgresql-${pgsql_ver}.tar.gz
  pushd postgresql-${pgsql_ver} > /dev/null

  local config_opts="--prefix=${pgsql_install_dir} --with-openssl --with-zlib"
  if pkg-config --exists icu-uc 2>/dev/null || command -v icu-config >/dev/null 2>&1; then
    config_opts="${config_opts} --with-icu"
  fi
  if pkg-config --exists libsystemd 2>/dev/null; then
    config_opts="${config_opts} --with-systemd"
  fi
  if pkg-config --exists libxml-2.0 2>/dev/null; then
    config_opts="${config_opts} --with-libxml"
  fi

  ./configure ${config_opts}
  if [ $? -ne 0 ]; then
    echo "${CFAILURE}PostgreSQL configure failed! Please check config.log.${CEND}"
    kill -9 $$; exit 1
  fi

  make -j ${THREAD}
  if [ $? -ne 0 ]; then
    echo "${CFAILURE}PostgreSQL make failed!${CEND}"
    kill -9 $$; exit 1
  fi

  make install
  if [ $? -ne 0 ]; then
    echo "${CFAILURE}PostgreSQL make install failed!${CEND}"
    kill -9 $$; exit 1
  fi

  # Build & install core contrib extensions (pg_stat_statements, pgcrypto, uuid-ossp, etc.)
  make -C contrib -j ${THREAD}
  make -C contrib install

  chmod 755 ${pgsql_install_dir}
  chown -R postgres:postgres ${pgsql_install_dir}
  echo "${pgsql_install_dir}/lib" > /etc/ld.so.conf.d/pgsql.conf
  ldconfig > /dev/null 2>&1

  /bin/cp ${oneinstack_dir}/init.d/postgresql.service /lib/systemd/system/
  sed -i "s@=/usr/local/pgsql@=${pgsql_install_dir}@g" /lib/systemd/system/postgresql.service
  sed -i "s@PGDATA=.*@PGDATA=${pgsql_data_dir}@" /lib/systemd/system/postgresql.service
  systemctl daemon-reload
  systemctl enable postgresql
  popd > /dev/null

  su - postgres -c "${pgsql_install_dir}/bin/initdb -D ${pgsql_data_dir} -E UTF8 --auth-local=peer --auth-host=scram-sha-256"
  systemctl start postgresql
  sleep 3

  su - postgres -c "${pgsql_install_dir}/bin/psql -c \"ALTER USER postgres WITH PASSWORD '$dbpostgrespwd';\""
  sed -i 's@^host.*@#&@g' ${pgsql_data_dir}/pg_hba.conf
  sed -i 's@^local.*@#&@g' ${pgsql_data_dir}/pg_hba.conf
  echo 'local   all             postgres                                peer' >> ${pgsql_data_dir}/pg_hba.conf
  echo 'local   all             all                                     scram-sha-256' >> ${pgsql_data_dir}/pg_hba.conf
  echo 'host    all             all             127.0.0.1/32            scram-sha-256' >> ${pgsql_data_dir}/pg_hba.conf
  echo 'host    all             all             ::1/128                 scram-sha-256' >> ${pgsql_data_dir}/pg_hba.conf
  echo 'host    all             all             0.0.0.0/0               scram-sha-256' >> ${pgsql_data_dir}/pg_hba.conf
  sed -i "s@^#listen_addresses.*@listen_addresses = '*'@" ${pgsql_data_dir}/postgresql.conf
  sed -i "s@^#password_encryption.*@password_encryption = 'scram-sha-256'@" ${pgsql_data_dir}/postgresql.conf
  systemctl reload postgresql

  if [ -e "${pgsql_install_dir}/bin/psql" ]; then
    sed -i "s+^dbpostgrespwd.*+dbpostgrespwd='$dbpostgrespwd'+" ${oneinstack_dir}/options.conf
    echo "${CSUCCESS}PostgreSQL-${pgsql_ver} installed successfully! ${CEND}"
  else
    rm -rf ${pgsql_install_dir} ${pgsql_data_dir}
    echo "${CFAILURE}PostgreSQL-${pgsql_ver} install failed, Please contact the author! ${CEND}" && grep -Ew 'NAME|ID|ID_LIKE|VERSION_ID|PRETTY_NAME' /etc/os-release
    kill -9 $$; exit 1;
  fi
  popd > /dev/null

  [ -z "$(grep ^'export PATH=' /etc/profile)" ] && echo "export PATH=${pgsql_install_dir}/bin:\$PATH" >> /etc/profile
  [ -n "$(grep ^'export PATH=' /etc/profile)" -a -z "$(grep ${pgsql_install_dir} /etc/profile)" ] && sed -i "s@^export PATH=\(.*\)@export PATH=${pgsql_install_dir}/bin:\1@" /etc/profile
  . /etc/profile
}

Install_PostgreSQL18() {
  local detected_ver=$(ls ${oneinstack_dir}/src/postgresql-18.*.tar.gz 2>/dev/null | sort -V | tail -1 | sed -E 's/.*postgresql-(18\.[0-9]+)\.tar\.gz$/\1/')
  pgsql_ver=${detected_ver:-${pgsql18_ver:-18.7}}
  Install_PostgreSQL
}

Install_PostgreSQL19() {
  local detected_ver=$(ls ${oneinstack_dir}/src/postgresql-19.*.tar.gz 2>/dev/null | sort -V | tail -1 | sed -E 's/.*postgresql-(19\.[0-9]+)\.tar\.gz$/\1/')
  pgsql_ver=${detected_ver:-${pgsql19_ver:-19.0}}
  Install_PostgreSQL
}
