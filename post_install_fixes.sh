# Run the following to fix things

# Hue Kerberos Ticket Renewer issue - following may be required
kadmin.local -q "modprinc -maxrenewlife 7d hue/$(hsotname -f)@${REALM}"
kadmin.local -q "modprinc -maxrenewlife 7d krbtgt/${REALM}@${REALM}"