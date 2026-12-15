#!/bin/bash
# Program: cdp-deploy.sh
# Description: wrapper controlling the cdp deployment

err_msg() {

  echo "ERROR: $0 failed at `date`"
  echo "ErrMsg: $1"
  exit 1

}

# various checks to ensure deployment readiness
verify_setup() {
  # check you have configured a new license file
  if [ ${LICENSE} -eq 1 ]
  then
    if [ $(grep "Joe_Bloggs" license/license.txt) -gt 0 ]
    then
      err_msg "Set up a valid license file before proceeding"
    fi
  fi

  # Check if the paywall username/password has values, otherwise quit the script
  export TOQUIT=0
  #if [ -n "${REMOTE_PARCELS}" ]
  #then
  #    if [ -z "${PWALL_USER}" ];
  #    then
  #        echo "Please set a valid username for your PWALL_USER in repo.env"
  #        export TOQUIT=1
  #    fi
  #    if [ -z "${PWALL_PASS}" ];
  #    then
  #        echo "Please set a valid password for your PWALL_PASS in repo.env"
  #        export TOQUIT=1
  #    fi
  #fi
  
  # Check that we are the root user
  whoami | grep root > /dev/null
  if [ $? -ne 0 ]
  then
    echo "You need to run this script as the root user, or with sudo."
    export TOQUIT=1
  fi

  # If any of the above failed, then we need to quit
  if [ ${TOQUIT} -eq 1 ]
  then
    echo ""
    echo "Exiting..."
    exit 1
  fi

  # Make sure we have curl and wget installed
  yum -y install curl wget dmidecode

  # Set TimeZone
  ln -sf /usr/share/zoneinfo/${LOCALTZ} /etc/localtime

  # Find out if we are running on a specific cloud provider
  #dmidecode | grep -i 'Asset Tag: Amazon EC2'
  #if [ $? -eq 0 ] # we are on AWS
  #then
  #    export FQDN=$(curl -s ipinfo.io/hostname)
  #    if [ $? -ne 0 ]
  #    then
  #        export FQDN=$(curl -s ipinfo.io/ip)
  #    fi
  #fi

  # Check that we are running on CentOS7
 # cat /etc/os-release | grep VERSION_ID | grep 7 > /dev/null;
 # if [ $? -ne 0 ]
 # then
 #     echo "This system must be a CentOS7/RHEL7 based installation."
 #     echo ""
 #     echo "Suggested cloud image names:"
 #     echo "AWS: ami-ee6a718a "
 #     echo ""
 #     echo "Quitting...."
 #     exit 1;
 # fi

}

# setup an MIT KDC for the singlenode
kdc_setup() {

  if [ -z "${REALM}" ]
  then
    err_msg "REALM ${REALM} is missing but required"
  fi

  # install the kdc client and server packages
  dnf install -y openldap-clients krb5-workstation krb5-libs
  dnf install -y krb5-server

  # backup the /etc/krb5.conf and then amend it
  # you might prefer to change the existing /etc/krb5.conf manually
  cp -fp /etc/krb5.conf /etc/krb5.conf.$(date +"%Y%m%d%H%M%S")
  cat <<EOF > /etc/krb5.conf
# To opt out of the system crypto-policies configuration of krb5, remove the
# symlink at /etc/krb5.conf.d/crypto-policies which will not be recreated.
includedir /etc/krb5.conf.d/

[logging]
    default = FILE:/var/log/krb5libs.log
    kdc = FILE:/var/log/krb5kdc.log
    admin_server = FILE:/var/log/kadmind.log

[libdefaults]
    dns_lookup_realm = false
    ticket_lifetime = 24h
    renew_lifetime = 7d
    forwardable = true
    rdns = false
    pkinit_anchors = FILE:/etc/pki/tls/certs/ca-bundle.crt
    spake_preauth_groups = edwards25519
    dns_canonicalize_hostname = fallback
    qualify_shortname = ""
    default_realm = ${REALM}
    default_ccache_name = /tmp/krb5cc_%{uid}

[realms]
${REALM} = {
     kdc = $(hostname -f)
     admin_server = $(hostname -f)
 }

[domain_realm]
.$(hostname -d) = ${REALM}
$(hostname -d) = ${REALM}
EOF

  # setup KDC
  # Add max_renewable_life = 7d 0h 0m 0s for Hue Ticket Renewer
  cp -fp /var/kerberos/krb5kdc/kdc.conf /var/kerberos/krb5kdc/kdc.conf.$(date +"%Y%m%d%H%M%S")
  cat <<EOF > /var/kerberos/krb5kdc/kdc.conf
[libdefaults]
# Allow RC4 HMAC-MD5 for session keys (see CVE-2022-37966)
#allow_rc4 = true

[kdcdefaults]
    kdc_ports = 88
    kdc_tcp_ports = 88
    spake_preauth_kdc_challenge = edwards25519

[realms]
${REALM} = {
     master_key_type = aes256-cts-hmac-sha384-192
     acl_file = /var/kerberos/krb5kdc/kadm5.acl
     dict_file = /usr/share/dict/words
     default_principal_flags = +preauth
     admin_keytab = /var/kerberos/krb5kdc/kadm5.keytab
     supported_enctypes = aes256-cts-hmac-sha384-192:normal aes128-cts-hmac-sha256-128:normal aes256-cts-hmac-sha1-96:normal aes128-cts-hmac-sha1-96:normal camellia256-cts-cmac:normal camellia128-cts-cmac:normal arcfour-hmac-md5:normal
     # Supported encryption types for FIPS mode:
     #supported_enctypes = aes256-cts-hmac-sha384-192:normal aes128-cts-hmac-sha256-128:normal
     max_life = 24h 0m 0s
     max_renewable_life = 7d 0h 0m 0s
}
EOF

  cp -fp /var/kerberos/krb5kdc/kadm5.acl /var/kerberos/krb5kdc/kadm5.acl.$(date +"%Y%m%d%H%M%S")
  cat <<EOF > /var/kerberos/krb5kdc/kadm5.acl
*/admin@${REALM} *
EOF

  # setup the kdc
  printf "%s\n%s\n" "${PW}" "${PW}" | kdb5_util -r ${REALM} create -s -sf /var/kerberos/krb5kdc/.k5.${REALM}
  printf "%s\n%s\n" "${PW}" "${PW}" | kadmin.local -q "addprinc admin/admin@${REALM}"
  kadmin.local -q "getprinc admin/admin@${REALM}"
  systemctl enable --now krb5kdc kadmin

}

# Configure CM for Kerberos
configure_cm_krb() {

  curl -n -X PUT -H "Content-Type: application/json" \
    "$(hostname -f):${CM_PORT}/api/${APIV}/cm/config" -d "{
    \"items\": [
      { \"name\": \"KDC_TYPE\", \"value\": \"MIT KDC\" },
      { \"name\": \"KDC_HOST\", \"value\": \"$(hostname -f)\" },
      { \"name\": \"KDC_ADMIN_HOST\", \"value\": \"$(hostname -f)\" },
      { \"name\": \"SECURITY_REALM\", \"value\": \"${REALM}\" },
      { \"name\": \"KRB_ENC_TYPES\", \"value\": \"aes256-cts aes128-cts\" },
      { \"name\": \"KRB_MANAGE_KRB5_CONF\", \"value\": \"false\" }
    ]
  }"

  # Create a temporary restricted curl config file
  cat << EOF > ~/.kdc_import_curl
url = "${CM_PROTOCOL}://$(hostname -f):${CM_PORT}/api/${APIV}/cm/commands/importAdminCredentials"
request = "POST"
get = true
data-urlencode = "username=admin/admin@${REALM}"
data-urlencode = "password=${PW}"
EOF
  chmod 600 ~/.kdc_import_curl
  
  # Execute and remove the file immediately after
  curl -n -K ~/.kdc_import_curl && rm -f ~/.kdc_import_curl

}

# environment changes for the deployment
env_setup() {
  
  # curl cm admin creds
  cat << EOF > ~/.netrc
machine $(hostname -f)
login ${CM_USER}
password ${CM_PASS}
EOF
  chmod 600 ~/.netrc

  # Ensure passwordless SSH to self for Auto-TLS (generateCmca)
  if [ ! -f ~/.ssh/id_rsa ]; then
    ssh-keygen -t rsa -b 4096 -N "" -f ~/.ssh/id_rsa
  fi
  grep -q -F "$(cat /root/.ssh/id_rsa.pub)" /root/.ssh/authorized_keys 2>/dev/null || \
    cat /root/.ssh/id_rsa.pub >> ~/.ssh/authorized_keys
  chmod 700 /root/.ssh
  chmod 600 /root/.ssh/authorized_keys
  ssh-keyscan -H "$(hostname -f)" localhost 127.0.0.1 >> ~/.ssh/known_hosts 2>/dev/null  

  # Disable SELinux
  getenforce
  #  setenforce 0 > /dev/null 2> /dev/null
  #  sed -i 's/enforcing/disabled/' /etc/sysconfig/selinux
  
  # Disable Transparent Hugepages
  echo never > /sys/kernel/mm/transparent_hugepage/defrag
  echo never > /sys/kernel/mm/transparent_hugepage/enabled

}

# run mariadb setup as backend RDBMS
setup_mariadb() {
  curl -LsS https://r.mariadb.com/downloads/mariadb_repo_setup | sudo bash -s -- --mariadb-server-version="11.4"
  dnf makecache
  dnf install -y MariaDB-server MariaDB-client MariaDB-devel zlib-devel
  systemctl enable --now mariadb
  # Prompts: Enter current password (left empty) -> Switch to unix_socket? -> Change root password? -> Remove anonymous? -> Disallow remote root? -> Remove test db? -> Reload privileges?
  printf "\nn\nn\ny\ny\ny\ny\n" | sudo mariadb-secure-installation
  #mariadb-secure-installation
  echo "check mariadb setup"
  read ans

  wget https://downloads.mysql.com/archives/get/p/3/file/mysql-connector-j-8.0.33-1.el9.noarch.rpm
  dnf install -y mysql-connector-j-8.0.33-1.el9.noarch.rpm
  
  wget https://repo1.maven.org/maven2/org/mariadb/jdbc/mariadb-java-client/2.7.15/mariadb-java-client-2.7.15.jar -O /usr/share/java/mariadb-connector-java.jar
  ls -atl /usr/share/java
  # add this when CM is installed - ie delay till later in this script
  #cp -p /usr/share/java/mariadb-connector-java.jar /opt/cloudera/cm/lib/plugins/

  # not installing mysql-devel as using MariaDB-devel and zlib-devel instead
  # dnf install -y mysql-devel  
  dnf install -y xmlsec1 xmlsec1-openssl
  
  # not installing mariadb-connector-c-devel: MariaDB-devel supplies the MariaDB 10.11 headers/client library matching your server, and zlib-devel provides -lz so gcc should link cleanly
  # dnf install -y mariadb-connector-c-devel
  dnf install -y python3.12-devel python3.12-pip gcc pkgconf-pkg-config
  python3.12 -m pip install --upgrade pip
  pkg-config --exists libmariadb && echo "Headers found"
  pip3.12 install --no-cache-dir mysqlclient
  python3.12 -c "import MySQLdb; print(MySQLdb.version_info)"

  > cr_db_users_privs.sql
  for db in scm rman ranger hue hive oozie
  do
  
    if [ "${db}" = "ranger" ]
    then
      user="${db}admin"
    else
      user="${db}"
    fi
    echo "CREATE DATABASE ${db} DEFAULT CHARACTER SET utf8 DEFAULT COLLATE utf8_general_ci;" >> cr_db_users_privs.sql
    echo "CREATE USER '${user}'@'%' IDENTIFIED BY '${PW}';" >> cr_db_users_privs.sql
    echo "GRANT ALL ON ${db}.* TO '${user}'@'%' IDENTIFIED BY '${PW}';" >> cr_db_users_privs.sql
  
  done

  mariadb -v < cr_db_users_privs.sql
  mariadb -e "use mysql; select User, Host, Password from user;"

}

# run postgres as the backend RDBMS metadata repository for all the services
setup_postgres() {

# Setup PostgreSQL 10 repo, and install
yum -y install https://download.postgresql.org/pub/repos/yum/reporpms/EL-7-x86_64/pgdg-redhat-repo-latest.noarch.rpm
yum -y install postgresql10-server postgresql10
wget -O - https://jdbc.postgresql.org/download/postgresql-42.2.9.jar > /usr/lib/postgresql-jdbc.jar
/usr/pgsql-10/bin/postgresql-10-setup initdb

# Allow listeners from any host
sed -e 's,#listen_addresses = \x27localhost\x27,listen_addresses = \x27*\x27,g' -i /var/lib/pgsql/10/data/postgresql.conf

# Increase number of connections
sed -e 's,max_connections = 100,max_connections = 300,g' -i  /var/lib/pgsql/10/data/postgresql.conf

# Save the original & replace with a new pg_hba.conf
mv /var/lib/pgsql/10/data/pg_hba.conf /var/lib/pgsql/10/data/pg_hba.conf.backup

# Setup the new pg_hba.conf file
cat > /var/lib/pgsql/10/data/pg_hba.conf << EOF
  # TYPE  DATABASE        USER            ADDRESS                 METHOD
  local   all             all                                     peer
  host    scm             scm             0.0.0.0/0               md5
  host    das             das             0.0.0.0/0               md5
  host    hive            hive            0.0.0.0/0               md5
  host    hue             hue             0.0.0.0/0               md5
  host    oozie           oozie           0.0.0.0/0               md5
  host    ranger          rangeradmin     0.0.0.0/0               md5
  host    rman            rman            0.0.0.0/0               md5
  host    streamsmsgmgr   streamsmsgmgr   0.0.0.0/0               md5
  host    registry        registry        0.0.0.0/0               md5
  host    activitymonitor activitymonitor 0.0.0.0/0               md5
  host    schemaregistry  schemaregistry  0.0.0.0/0               md5
EOF

chown postgres:postgres /var/lib/pgsql/10/data/pg_hba.conf;
chmod 600 /var/lib/pgsql/10/data/pg_hba.conf

# Enable and start PostgreSQL
systemctl enable postgresql-10.service
systemctl start postgresql-10.service

# Create a DDL file for all our DBs
cat > /tmp/create_ddl_cdp.sql << EOF
CREATE ROLE activitymonitor LOGIN PASSWORD '${PW}';
CREATE ROLE das LOGIN PASSWORD '${PW}';
CREATE ROLE hive LOGIN PASSWORD '${PW}';
CREATE ROLE hue LOGIN PASSWORD '${PW}';
CREATE ROLE oozie LOGIN PASSWORD '${PW}';
CREATE ROLE rangeradmin LOGIN PASSWORD '${PW}';
CREATE ROLE rman LOGIN PASSWORD '${PW}';
CREATE ROLE scm LOGIN PASSWORD '${PW}';
CREATE ROLE streamsmsgmgr LOGIN PASSWORD '${PW}';
CREATE ROLE registry LOGIN PASSWORD '${PW}';
CREATE ROLE schemaregistry LOGIN PASSWORD '${PW}';
CREATE DATABASE activitymonitor OWNER activitymonitor ENCODING 'UTF-8';
CREATE DATABASE das OWNER das ENCODING 'UTF-8';
CREATE DATABASE hive OWNER hive ENCODING 'UTF-8';
CREATE DATABASE hue OWNER hue ENCODING 'UTF-8';
CREATE DATABASE oozie OWNER oozie ENCODING 'UTF-8';
CREATE DATABASE ranger OWNER rangeradmin ENCODING 'UTF-8';
CREATE DATABASE rman OWNER rman ENCODING 'UTF-8';
CREATE DATABASE scm OWNER scm ENCODING 'UTF-8';
CREATE DATABASE streamsmsgmgr OWNER scm ENCODING 'UTF-8';
CREATE DATABASE registry OWNER scm ENCODING 'UTF-8';
CREATE DATABASE schemaregistry OWNER schemaregistry ENCODING 'UTF-8';
EOF

# Run the sql file to create the schema for all DB’s
su - postgres -c 'psql < /tmp/create_ddl_cdp.sql'

}

# Install additional dependencies
install_setup_deps() {

  #yum --nogpgcheck -y install java-1.8.0-openjdk-devel mlocate telnet at jq rng-tools vim nc python3-pip.noarch
  dnf install -y java-17-openjdk-devel mlocate at jq rng-tools vim nc

  # We'll need atd later on to schedule additional steps
  systemctl enable atd
  systemctl start atd

  systemctl enable rngd
  systemctl start rngd

}

# Download Cloudera Manager repo and install
download_cm() {

  if [ -n "${PWALL_USER}" ] || [ -n "${PWALL_PASS}" ]
  then
    if [ -z "${PWALL_USER}" ] || [ -z "${PWALL_PASS}" ]
    then
      err_msg "PWALL_USER and PWALL_PASS require to be set if you have a valid license"
    fi
    wget $CM_BASEURL/cloudera-manager.repo -P /etc/yum.repos.d/
    #sed -e "s,username=changeme,username="${PWALL_USER}",g" -i /etc/yum.repos.d/cloudera-manager.repo
    #sed -e "s,password=changeme,password="${PWALL_PASS}",g" -i /etc/yum.repos.d/cloudera-manager.repo
    #sed -i "s/archive/${PWALL_USER}:${PWALL_PASS}@archive/g" /etc/yum.repos.d/cloudera-manager.repo
  else
    wget $CM_BASEURL/cloudera-manager-trial.repo -P /etc/yum.repos.d/
  fi
  # Import the GPG Key
  rpm --import $CM_BASEURL/RPM-GPG-KEY-cloudera

}

# Install CM Server & Agent
install_cm() {
  if [ ${LOCALREPO} -eq 1 ]
  then
    # tbc
    dnf -y install ${LOCAL_CM_SERVER} cloudera-manager-agent
    dnf -y install cloudera-manager-server
  else
    dnf -y install cloudera-manager-server cloudera-manager-agent
  fi
}

# Run the prepare script for SCM db
prep_scm_db() {
  /opt/cloudera/cm/schema/scm_prepare_database.sh ${DB} scm scm ${PW}
}

# Setup AutoTLS for Cloudera Manager and Services
setup_autotls() {
  #JAVA_HOME=/usr/lib/jvm/java-1.8.0-openjdk/ /opt/cloudera/cm-agent/bin/certmanager --location /opt/cloudera/CMCA setup --configure-services
  echo "AutoTLS - TBD"
}

# Download CSDs to /opt/cloudera/csd
download_cfm_csds() {

  if [ ${CDPONLY} -eq 0 ]
  then
    if [ -n "${CFM_NIFI_CSD_URL}" ]; then wget ${CFM_NIFI_CSD_URL} -P /opt/cloudera/csd/; fi
    if [ -n "${STREAMS_MESSAGING_MANAGER_CSD_URL}" ]; then wget ${STREAMS_MESSAGING_MANAGER_CSD_URL} -P /opt/cloudera/csd/; fi
    if [ -n "${SCHEMAREGISTRY_CSD_URL}" ]; then wget ${SCHEMAREGISTRY_CSD_URL} -P /opt/cloudera/csd/; fi
    if [ -n "${CFM_NIFIREG_CSD_URL}" ]; then wget ${CFM_NIFIREG_CSD_URL} -P /opt/cloudera/csd/; fi
    chown cloudera-scm:cloudera-scm -R /opt/cloudera/csd/*
  fi

}

# Start the CM services
start_cm() {
  # Point agent to the FQDN (required so Auto-TLS hostname verification matches the server cert)
  sed -i "s/^server_host=.*/server_host=${FQDN}/" /etc/cloudera-scm-agent/config.ini
  
  # Start the Cloudera Node Agent
  systemctl enable cloudera-scm-agent
  systemctl start cloudera-scm-agent

  # Start the CM Server
  systemctl enable cloudera-scm-server
  systemctl start cloudera-scm-server
  echo "Please wait while Cloudera Manager Server starts up:"

  # Wait for CM to run on port 7183
  RET=1
  while [ $RET -eq 1 ]; do
    echo -n .; sleep 2
    echo "" | nc -v localhost ${CM_PORT} > /dev/null 2> /dev/null
    RET=$?
  done
}

# Setup license if have one
install_license() {
  curl -i -X POST -F license=@license/license.txt -n -H "Content-Type:multipart/form-data" ${CM_PROTOCOL}://${FQDN}:${CM_PORT}/api/${APIV}/cm/license
}

# Setup the template for installation
setup_deployment_template() {

  if [ ${SECURE} -eq 1 ]
  then
    SECURE_TEMPLATE_SUFFIX="_secure"
  else
    SECURE_TEMPLATE_SUFFIX=""
  fi

  if [ ${CDPONLY} -eq 1 ]
  then
    # Install only Base CDP, no CDF
    cat cluster_template_base${SECURE_TEMPLATE_SUFFIX}.json > ${TMP_DT_FILE}
  else
    # Install CDP and CDF
    cat cluster_template_full${SECURE_TEMPLATE_SUFFIX}.json > ${TMP_DT_FILE}
  fi

  sed  -i "s/xxCM_VERSIONxx/${CM_VERSION}/g" ${TMP_DT_FILE}
  sed  -i "s/xxCDP_VERSIONxx/${CDP_VERSION}/g" ${TMP_DT_FILE}
  sed  -i "s/xxCDP_FULL_VERSIONxx/${CDP_FULL_VERSION}/g" ${TMP_DT_FILE}
  sed  -i "s/xxFQDNxx/${FQDN}/g" ${TMP_DT_FILE}
  sed  -i "s/xxPWxx/${PW}/g" ${TMP_DT_FILE}
  sed  -i "s/xxDBxx/${DB}/g" ${TMP_DT_FILE}
  sed  -i "s/xxDBPORTxx/${DBPORT}/g" ${TMP_DT_FILE}

}

# Setup Cloudera Manager Python3 SDK
setup_cm_sdk() {
  pip3.12 install cm_client
}

# Install CMS and CDP clusters
install_cms_and_cdp() {

  local PARCEL_ARG=""

  if [ "${LOCALREPO}" -eq 1 ] && [ -n "${LOCAL_PARCELS}" ]; then
    PARCEL_ARG="--parcelsuri ${LOCAL_PARCELS}"
  elif [ -n "${REMOTE_PARCELS}" ]; then
    PARCEL_ARG="--parcelsuri ${REMOTE_PARCELS}"
  fi

  python3.12 cm_install.py \
    --hostname "${FQDN}" \
    --cdponly "${CDPONLY}" \
    --localrepo "${LOCALREPO}" \
    ${PARCEL_ARG} \
    --cmprotocol "${CM_PROTOCOL}" \
    --cmport "${CM_PORT}" \
    --password "${CM_PASS}" \
    --license "${LICENSE}" \
    --apiversion "${APIV}" \
    --dbtype "${DB}" \
    --pwd "${PW}" \
    --secure "${SECURE}" \
    --realm "${REALM}" \
    --sshkey "/root/.ssh/id_rsa" || err_msg "cm_install.py failed"

  # After Auto-TLS completes inside cm_install.py, CM runs on HTTPS port 7183
  if [ "${SECURE}" -eq 1 ]; then
    export CM_PROTOCOL="https"
    export CM_PORT="7183"
  fi
}

# Post install/setup bits and pieces
epilogue() {

  CM_INSTALL_INFO_FILE=/root/cm_install.txt
  if [ ! -f ${CM_INSTALL_INFO_FILE} ]
  then
    echo ""
    echo "Add the following to your hosts file:" | tee -a ${CM_INSTALL_INFO_FILE}
    ipaddr=$(hostname -I | awk '{print $1}')
    echo ${ipaddr} | grep '192.168.0.' > /dev/null
    if [ $? -eq 0 ]
    then
        echo "${ipaddr} $(hostname -f)" | tee -a ${CM_INSTALL_INFO_FILE}
    else
        ipaddr=$(curl -s ipinfo.io/ip)
        echo "${ipaddr} ${FQDN}" | tee -a ${CM_INSTALL_INFO_FILE}
    fi
    echo "" | tee -a ${CM_INSTALL_INFO_FILE} 
    
    echo "You can now browse to: ${CM_PROTOCOL}://${FQDN}:${CM_PORT}" | tee -a ${CM_INSTALL_INFO_FILE}
    echo "username: ${CM_USER}" | tee -a ${CM_INSTALL_INFO_FILE}
    echo "password: ${CM_PASS}" | tee -a ${CM_INSTALL_INFO_FILE}
    
    echo "echo '" >> /root/.bash_profile
    cat ${CM_INSTALL_INFO_FILE}  >> /root/.bash_profile
    echo "'" >> /root/.bash_profile
    
  fi
 
  echo "Cluster installation will take a little while to complete"
  echo ""
  echo "Note - if the install_cms_and_cdp step fails, you may need to cleanup the following in CM before rerunning:"
  echo ""
  echo "       * delete CMS"
  echo "       * delete the host"
  echo '       * delete the "singlenode" cluster'
  echo ""

}

# Main

# Check that we "in" our directory
ls -l cdp-deploy.sh > /dev/null 2> /dev/null
if [ $? -ne 0 ]
then
  BASEDIR=$(dirname "$0")
  cd ${BASEDIR}
fi

# Setup script variables - note some in repo.env file
if [ ! -f secrets.env ] || [ ! -f repo.env ]
then
  err_msg "Missing mandatory repo.env secrets.env file(s)"
fi
# repo.env sources secrets.env
source ./repo.env

export FQDNx="$(hostname -f)" # There will be an annoying space added to the end. Next command will clear it with xargs
export FQDN=$(echo $FQDNx | xargs)
export TMP_DT_FILE=/tmp/cluster_template.json

# TBD - ensure this only runs once - this is currently not being used
# Generate a 12 char random password
RAND_STRING="a$(echo "$(date)$(hostname)" | md5sum);"
RAND_PW=$(echo ${RAND_STRING:0:12})

# bit brutal - for rerunnability
rm -f /etc/yum.repos.d/cloudera-manager*.repo

verify_setup                    # checks pre deployment
env_setup                       # env settings for the deployment

case ${DB} in
postgresql) setup_postgres                  # postgres used as the backing rdbms
            ;;
mariadb)    setup_mariadb                   # mariadb  used as the backing rdbms
            export ORIGDB=${DB}
            export DB=mysql
            ;;
mysql)      err_msg "Currently ${DB} is an unsupported DB"
            ;;
*)          err_msg "Currently ${DB} is an unsupported DB"
            ;;
esac

install_setup_deps              # install deps including jdk

download_cm                     # download the cm packages
install_cm                      # install cm server, daemons and agents
# mariadb connector workaround
if [ "${ORIGDB}" = "mariadb" ]
then
  cp -p /usr/share/java/mariadb-connector-java.jar /opt/cloudera/cm/lib/plugins/
fi
prep_scm_db                     # install the scm database
#setup_autotls                   # TBC
if [ ${SECURE} -eq 1 ]
then
  kdc_setup                       # set up kdc
fi

# Force initial bootstrap protocol/port to HTTP:7180 before Auto-TLS switches CM to HTTPS:7183
export CM_PROTOCOL="http"
export CM_PORT="7180"

download_cfm_csds               # for nifi and streaming 
start_cm                        # start CM

install_license                 # install the license via a file if available and enabled in repo.env file

# Moved to the cm_install.py script
#if [ ${SECURE} -eq 1 ]
#then
#  configure_cm_krb              # configure CM for Kerberos
#fi

setup_deployment_template       # replace version specific patterns in the deployment template
setup_cm_sdk                    # use the cm python api client to set some of this up
install_cms_and_cdp             # calls cm_install.py python script to install CMS and CDP

epilogue                        # completion messages