# Run the following to fix things

# Hue Kerberos Ticket Renewer issue - following may be required
kadmin.local -q "modprinc -maxrenewlife 7d hue/$(hostname -f)@${REALM}"
kadmin.local -q "modprinc -maxrenewlife 7d krbtgt/${REALM}@${REALM}"

# Ranger SetupPluginServices

#curl -k -i -u admin -X GET "https://$(hostname -f):7183/api/v54/clusters/singlenode/services/ranger/commandsByName"
curl -n -k -H "Content-Type: application/json" -X POST "https://$(hostname -f):${CM_PORT}/api/${APIV}/clusters/singlenode/services/ranger/commands/SetupPluginServices"

# generating missing credentials
curl -n -X POST "https://$(hostname -f):${CM_PORT}/api/${APIV}/cm/commands/generateCredentials"