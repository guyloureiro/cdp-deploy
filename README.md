# cdp-deploy

cdp-deploy is a bash script that will install a full single node CDP Data Center cluster using Cloudera Manager. The aim is that cdp-deploy will always install the latest version of CDP and Cloudera Manager which is currently available for download from the [Cloudera website](https://www.cloudera.com/downloads.html).<br />
You will require a paywall username/password to download the bits and install. If you have access to CDF and its components, you can also set a flag for cdp-deploy to install those bits as well. 

Note this is a fork of Willie Engelbrecht's code here: https://github.com/willie-engelbrecht/cdp-deploy

Latest installation version: CDP 7.3.4
![alt text](https://github.com/gloureiro/cdp-deploy/blob/master/images/cdpdc.jpg "CDP")

### Requirements
cdp-deploy works only on RHEL 8.10 or RHEL 9.6+ (not yet 10.2+). 
OpenJDK 17 will be used. 
MariaDB 10.11 works - having issues with 11.4 as mariadb is diverging from mysql
PostgreSQL 14-18 should work - refactor required and still to be tested.

Your system needs at minimum 32GB RAM, 8 CPU and at least 100GB disk space. <br />
A good instance type on AWS would be: m5.4xlarge

An Internet connection is also required, as cdp-deploy will download various files required to perform the automated installation.

If your installation fails, you will need to Stop and Delete CMS and Stop and Delete the singlenode cluster.
You may also need to delete additions to the file system e.g. /dfs/nn etc 

### Usage
The general gist to use cdp-deploy:
```
yum -y install git
git clone https://github.com/gloureiro/cdp-deploy.git

# for licensed version - add your license file here
./cdp-deploy/license/license.txt

# Check the settings in ./cdp-deploy/repo.env and ./cdp-deploy/secrets.env reflect your desired setup
# Then run the script
./cdp-deploy/cdp-deploy.sh
```

If you have access to CDF through your trial period or as a customer, you can also direct cdp-deploy to add these components (NiFi, SMM, Schema Registry, Flow Registry) to the installation. You need to edit repo.env, and change the value to 0:
```
export CDPONLY=0
```

By default cdp-deploy will setup and download repositories directly from the internet. However it is also possible to use cdp-deploy in an "offline" mode, by editing the repo.env file and changing the value to 1 for:
```
export LOCALREPO=1
```

By default cdp-deploy will setup a secure cluster - i.e. one with AutoTLS and Kerberos (mostly) enabled (some UIs have no Kerberos).
Solr is not yet setup for Kerberos (solr_security_authentication = simple not kerberos)
To enable secure cluster build, set:
```
export SECURE=1
```


### Post installation
When cdp-deploy is finished, it will print the following to screen, as well as save it to /root/cm_install.txt
```
Add the following to your hosts file:
192.168.0.125 cdp-7.3.4-test-0.home.local

You can now browse to: http://cdp-7.3.4-test-0.home.local:7180
username: admin
password: admin
```

### Components
cdp-deploy will fully install the following components:
  * Atlas
  * HBase
  * HDFS
  * Hive
  * Hue
  * Kafka
  * Ranger
  * SOLR
  * Spark3_On_YARN
  * Sqoop
  * Tez
  * Oozie
  * YARN
  * Zookeeper

