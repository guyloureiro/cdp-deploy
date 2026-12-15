# Run the following to fix things

# Hue Kerberos Ticket Renewer issue - following may be required
kadmin.local -q "modprinc -maxrenewlife 7d hue/$(hostname -f)@${REALM}"
kadmin.local -q "modprinc -maxrenewlife 7d krbtgt/${REALM}@${REALM}"

# Ranger SetupPluginServices

#curl -k -i -u admin -X GET "https://$(hostname -f):7183/api/v54/clusters/singlenode/services/ranger/commandsByName"
curl -n -k -H "Content-Type: application/json" -X POST "https://$(hostname -f):${CM_PORT}/api/${APIV}/clusters/singlenode/services/ranger/commands/SetupPluginServices"

# generating missing credentials
curl -n -X POST "https://$(hostname -f):${CM_PORT}/api/${APIV}/cm/commands/generateCredentials"

# If the FirstRun fails after the parcels have been deployed - run this
ls -al /opt/cloudera/parcels/CDH/
touch /opt/cloudera/parcels/CDH/.dont_delete

# If you need to change the permissions on hdfs
export KRB5CCNAME=/tmp/tmpprv.krb
kinit -kt $(ls -1tr /var/run/cloudera-scm-agent/process/*-hdfs-NAMENODE/hdfs.keytab | tail -1) hdfs/$(hostname -f)

# Oozie file replication 3 => 1 replicas
hdfs fsck -includeSnapshots -showprogress
hdfs dfs -setrep -R -w 1 /user/oozie
hdfs fsck -includeSnapshots -showprogress

# CMS setting changes
# HMON Java Heap settings recommendations: Heap Size 1GB and Non-Java Memory 2GB 
curl -k -u admin -X PUT \
  -H "Content-Type: application/json" \
  "https://$(hostname -f):7183/api/v58/cm/service/roleConfigGroups/mgmt-HOSTMONITOR-BASE/config" \
  -d '{
    "items": [
      {
        "name": "firehose_heapsize",
        "value": "1073741824"
      },
      {
        "name": "firehose_non_java_memory_bytes",
        "value": "2147483648"
      }
    ]
  }'

# HMON Java Heap settings recommendations: Heap Size 2GB and Non-Java Memory 12GB 
curl -k -u admin -X PUT \
-H "Content-Type: application/json" \
"https://$(hostname -f):7183/api/v58/cm/service/roleConfigGroups/mgmt-SERVICEMONITOR-BASE/config" \
-d '{
  "items": [
    {
      "name": "firehose_heapsize",
      "value": "1073741824"
    },
    {
      "name": "firehose_non_java_memory_bytes",
      "value": "2147483648"
    }
  ]
}'