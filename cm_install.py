#!/bin/env python3
import os
import sys
import time
import json
import hashlib
import subprocess
import urllib3
from optparse import OptionParser
from collections import namedtuple
import cm_client
from cm_client.rest import ApiException

urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

# Global defaults (overridden by CLI options / env vars)
hostname = 'localhost'
password = os.environ.get('CM_PASS', 'admin')
localrepo = '0'
parcelsuri = ''
license_flag = '0'
cm_protocol = 'http'
port = '7180'
api_version = 'v58'
dbtype = 'mysql'
pwd = os.environ.get('PW', '')
secure = int(os.environ.get('SECURE', '0'))
realm = os.environ.get('REALM', '')
ssh_user = os.environ.get('SSH_USER', 'root')
ssh_key_path = os.environ.get('SSH_KEY_PATH', '/root/.ssh/id_rsa')
api_client = None


def build_api_client(proto, host, cm_port, api_ver, user, passwd, ca_cert=None):
    """Builds a cm_client ApiClient for HTTP or HTTPS."""
    cm_client.configuration.username = user
    cm_client.configuration.password = passwd

    if proto == 'https':
        if ca_cert and os.path.exists(ca_cert):
            cm_client.configuration.verify_ssl = True
            cm_client.configuration.ssl_ca_cert = ca_cert
        else:
            cm_client.configuration.verify_ssl = False
    else:
        cm_client.configuration.verify_ssl = False

    api_url = f"{proto}://{host}:{cm_port}/api/{api_ver}"
    return cm_client.ApiClient(api_url)


def wait_for_command(cmd, poll_interval=5):
    """Polls an asynchronous CM command until it completes."""
    if cmd is None:
        return None
    commands_api = cm_client.CommandsResourceApi(api_client)
    print(f"[INFO] Waiting for command '{cmd.name}' (ID: {cmd.id})...")
    while cmd.active:
        time.sleep(poll_interval)
        cmd = commands_api.read_command(cmd.id)
    if not cmd.success:
        raise RuntimeError(
            f"Command '{cmd.name}' (ID: {cmd.id}) failed: {cmd.result_message}"
        )
    print(f"[OK] Command '{cmd.name}' (ID: {cmd.id}) completed.")
    return cmd


def saveClusterTemplate():
    cluster_api_instance = cm_client.ClustersResourceApi(api_client)
    api_response = cluster_api_instance.read_clusters(view='SUMMARY')
    for cluster in api_response.items:
        template = cluster_api_instance.export(cluster.name)
        json_dict = api_client.sanitize_for_serialization(template)
        with open('/tmp/cluster_template.json', 'w') as out_file:
            json.dump(json_dict, out_file, indent=4, sort_keys=True)
        print(cluster.name, "-", cluster.full_version)


def acceptTrial():
    api_instance = cm_client.ClouderaManagerResourceApi(api_client)
    try:
        api_instance.begin_trial()
    except ApiException as e:
        print(f"[WARN] begin_trial returned: {e}")


def loadLocalRepo():
    cm_api_instance = cm_client.ClouderaManagerResourceApi(api_client)
    new_cm_config = cm_client.ApiConfig(name='REMOTE_PARCEL_REPO_URLS', value=parcelsuri)
    cm_api_instance.update_config(body=cm_client.ApiConfigList([new_cm_config]))


def appendRemoteRepo():
    if not parcelsuri:
        return
    cm_api_instance = cm_client.ClouderaManagerResourceApi(api_client)
    cm_configs = cm_api_instance.get_config(view='full')
    old_urls = ''
    for cm_config in cm_configs.items:
        if cm_config.name == 'REMOTE_PARCEL_REPO_URLS' and cm_config.value:
            old_urls = cm_config.value

    url_list = [u.strip() for u in old_urls.split(',') if u.strip()]
    for new_u in [u.strip() for u in parcelsuri.split(',') if u.strip()]:
        if new_u not in url_list:
            url_list.append(new_u)

    new_cm_config = cm_client.ApiConfig(name='REMOTE_PARCEL_REPO_URLS', value=','.join(url_list))
    cm_api_instance.update_config(body=cm_client.ApiConfigList([new_cm_config]))


def get_host_resource(target_host):
    api_instance = cm_client.HostsResourceApi(api_client)
    api_host_response = [
        x for x in api_instance.read_hosts(view='summary').items
        if target_host == x.hostname
    ]
    if not api_host_response:
        raise RuntimeError(f"Host '{target_host}' not found in Cloudera Manager.")
    return api_host_response[0]


def setupCMS():
    """Step 1: Create, configure, and start Cloudera Management Service."""
    service_name = 'mgmt'
    service_type = 'MGMT'

    services_instance = cm_client.MgmtServiceResourceApi(api_client)
    mgmt_role_instance = cm_client.MgmtRolesResourceApi(api_client)
    rcg_instance = cm_client.MgmtRoleConfigGroupsResourceApi(api_client)

    try:
        existing = services_instance.read_service()
        print(f"[INFO] CMS already exists (state: {existing.service_state}).")
    except ApiException as e:
        if e.status == 404:
            services_instance.setup_cms(
                body=cm_client.ApiService(
                    name=service_name,
                    type=service_type,
                    display_name='Cloudera Management Service'
                )
            )
            host_id = getattr(get_host_resource(hostname), 'host_id', None)

            role_list = []
            for role_type in ["REPORTSMANAGER", "EVENTSERVER", "HOSTMONITOR", "ALERTPUBLISHER", "SERVICEMONITOR"]:
                role_name = f"{service_name}-{role_type}-{hashlib.md5(hostname.encode('utf-8')).hexdigest()}"
                role_list.append({"name": role_name, "type": role_type, "hostRef": {"hostId": host_id}})

            mgmt_role_instance.create_roles(body=cm_client.ApiRoleList(role_list))

            rcgs = rcg_instance.read_role_config_groups()
            for rcg in rcgs.items:
                if rcg.role_type == 'REPORTSMANAGER':
                    rcg_instance.update_config(
                        rcg.name,
                        message=None,
                        body=cm_client.ApiConfigList([
                            {'name': 'headlamp_database_host', 'value': hostname},
                            {'name': 'headlamp_database_name', 'value': 'rman'},
                            {'name': 'headlamp_database_user', 'value': 'rman'},
                            {'name': 'headlamp_database_password', 'value': pwd},
                            {'name': 'headlamp_database_type', 'value': dbtype},
                            {'name': 'headlamp_heapsize', 'value': '1073741824'}
                        ])
                    )
        else:
            raise

    start_cmd = services_instance.start_command()
    wait_for_command(start_cmd)

def configureAutoTLS():
    """Step 2: Enable Auto-TLS via generateCmca, restart CM Server/Agent, and reconnect on HTTPS:7183."""
    global api_client, cm_protocol, port

    cm_api = cm_client.ClouderaManagerResourceApi(api_client)
    print("[STEP 2] Configuring Auto-TLS via generateCmca...")

    private_key_str = None
    expanded_key_path = os.path.expanduser(ssh_key_path) if ssh_key_path else None
    if expanded_key_path and os.path.exists(expanded_key_path):
        with open(expanded_key_path, 'r') as kf:
            private_key_str = kf.read()

    cmca_args = cm_client.ApiGenerateCmcaArguments(
        ssh_port=22,
        user_name=ssh_user,
        password=None if private_key_str else pwd,
        private_key=private_key_str,
        custom_ca=False,
        interpret_as_filenames=False,
        location='/opt/cloudera/CMCA'
    )

    cmd = cm_api.generate_cmca(body=cmca_args)
    wait_for_command(cmd)

    # generateCmca configures TLS keystores/truststores but does NOT restart the CM daemon
    print("[INFO] Restarting cloudera-scm-server and cloudera-scm-agent to activate HTTPS:7183...")
    subprocess.run(["systemctl", "restart", "cloudera-scm-server"], check=True)
    subprocess.run(["systemctl", "restart", "cloudera-scm-agent"], check=True)

    # Reconnect over HTTPS port 7183
    ca_cert_path = '/var/lib/cloudera-scm-server/certmanager/trust-store/cm-auto-in_cluster_ca_cert.pem'
    for _ in range(36):
        try:
            candidate = build_api_client('https', hostname, '7183', api_version, 'admin', password, ca_cert=ca_cert_path)
            test_api = cm_client.ClouderaManagerResourceApi(candidate)
            ver = test_api.get_version()
            api_client = candidate
            cm_protocol = 'https'
            port = '7183'
            print(f"[OK] Reconnected to Cloudera Manager over HTTPS:7183 (version: {ver.version}).")
            return
        except Exception:
            time.sleep(5)

    raise RuntimeError("Timed out waiting for Cloudera Manager to respond on HTTPS port 7183 after Auto-TLS.")


def configureKerberos():
    """Step 3: Configure MIT KDC, import admin creds, generate credentials, and restart CMS."""
    if not realm:
        raise ValueError("REALM must be provided when SECURE=1.")

    cm_api = cm_client.ClouderaManagerResourceApi(api_client)
    mgmt_api = cm_client.MgmtServiceResourceApi(api_client)

    print(f"[STEP 3] Configuring CM Kerberos for realm {realm}...")
    krb_configs = cm_client.ApiConfigList(items=[
        cm_client.ApiConfig(name="KDC_TYPE", value="MIT KDC"),
        cm_client.ApiConfig(name="KDC_HOST", value=hostname),
        cm_client.ApiConfig(name="KDC_ADMIN_HOST", value=hostname),
        cm_client.ApiConfig(name="SECURITY_REALM", value=realm),
        cm_client.ApiConfig(name="KRB_ENC_TYPES", value="aes256-cts aes128-cts"),
        cm_client.ApiConfig(name="KRB_MANAGE_KRB5_CONF", value="false")
    ])
    cm_api.update_config(body=krb_configs)

    import_cmd = cm_api.import_admin_credentials(
        username=f"admin/admin@{realm}",
        password=pwd
    )
    wait_for_command(import_cmd)

    # Generate credentials and restart CMS so CMS services pick up both Auto-TLS and Kerberos
    print("[INFO] Generating credentials and restarting Cloudera Management Service...")
    gen_cmd = cm_api.generate_credentials_command()
    wait_for_command(gen_cmd)

    cms_restart = mgmt_api.restart_command()
    wait_for_command(cms_restart)


def loadTemplateThenInstall():
    """Step 4: Import cluster template (triggers GenerateCredentials & FirstRun automatically)."""
    with open('/tmp/cluster_template.json') as in_file:
        json_str = in_file.read()

    Response = namedtuple("Response", "data")
    dst_cluster_template = api_client.deserialize(
        response=Response(json_str),
        response_type=cm_client.ApiClusterTemplate
    )

    cm_api_instance = cm_client.ClouderaManagerResourceApi(api_client)
    command = cm_api_instance.import_cluster_template(body=dst_cluster_template)
    wait_for_command(command, poll_interval=10)


if __name__ == "__main__":
    optp = OptionParser()
    optp.add_option("-n", "--hostname",   dest="hostname",   help="Hostname of the system")
    optp.add_option("-d", "--dbtype",     dest="dbtype",     help="DB type - postgresql or mysql (for mariadb)")
    optp.add_option("-r", "--pwd",        dest="pwd",        help="Database & KDC admin password")
    optp.add_option("-b", "--cdponly",    dest="cdponly",    help="Install only CDP")
    optp.add_option("-l", "--localrepo",  dest="localrepo",  help="Use local repositories")
    optp.add_option("-c", "--parcelsuri", dest="parcelsuri", help="URLS of parcel location")
    optp.add_option("-p", "--password",   dest="password",   help="CM admin password")
    optp.add_option("-a", "--apiversion", dest="apiversion", help="CM API version")
    optp.add_option("-x", "--cmport",     dest="cmport",     help="CM port")
    optp.add_option("-y", "--cmprotocol", dest="cmprotocol", help="CM protocol - http or https")
    optp.add_option("-z", "--license",    dest="license",    help="1 if license/license.txt provided, 0 for trial")
    optp.add_option("-s", "--secure",     dest="secure",     help="1 to enable Auto-TLS and Kerberos, 0 otherwise")
    optp.add_option("-k", "--realm",      dest="realm",      help="Kerberos REALM (e.g., EXAMPLE.COM)")
    optp.add_option("-i", "--sshkey",     dest="sshkey",     help="Path to SSH private key for Auto-TLS")
    opts, args = optp.parse_args()

    if opts.hostname:
        hostname = str(opts.hostname)
    if opts.localrepo:
        localrepo = str(opts.localrepo)
    if opts.parcelsuri:
        parcelsuri = opts.parcelsuri
    if opts.password:
        password = opts.password
    if opts.apiversion:
        api_version = opts.apiversion
    if opts.cmport:
        port = str(opts.cmport)
    if opts.license:
        license_flag = str(opts.license)
    if opts.cmprotocol:
        cm_protocol = opts.cmprotocol
    if opts.dbtype:
        dbtype = opts.dbtype
    if opts.pwd:
        pwd = opts.pwd
    if opts.secure is not None:
        secure = int(opts.secure)
    if opts.realm:
        realm = opts.realm
    if opts.sshkey:
        ssh_key_path = opts.sshkey

    api_client = build_api_client(cm_protocol, hostname, port, api_version, 'admin', password)
    print(f"Hostname: {hostname} | Initial Endpoint: {cm_protocol}://{hostname}:{port}/api/{api_version}")

    if license_flag == '0':
        print("Accepting the trial license")
        if not parcelsuri:
            parcelsuri = 'https://archive.cloudera.com/cdh7/7.1.8.0/parcels/'
        acceptTrial()

    if localrepo == '1' and parcelsuri:
        print("Loading local parcel repository location")
        loadLocalRepo()
    elif parcelsuri:
        print("Appending remote parcel repos")
        appendRemoteRepo()

    print("Sleeping for 10 seconds")
    time.sleep(10)

    print("[STEP 1] Setting up Cloudera Management Service")
    setupCMS()

    if secure == 1:
        configureAutoTLS()
        configureKerberos()

    print("[STEP 4] Loading template then starting automated install + FirstRun")
    loadTemplateThenInstall()