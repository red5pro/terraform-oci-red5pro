locals {
  standalone                       = var.type == "standalone"
  cluster                          = var.type == "cluster"
  autoscale                        = var.type == "autoscale"
  vcn                              = var.type == "vcn"
  cluster_or_autoscale             = local.cluster || local.autoscale
  vcn_id                           = oci_core_vcn.red5pro_vcn.id
  vcn_name                         = oci_core_vcn.red5pro_vcn.display_name
  vcn_cidr_block                   = oci_core_vcn.red5pro_vcn.cidr_block
  subnet_id                        = oci_core_subnet.red5pro_vcn_subnet_public.id
  subnet_name                      = oci_core_subnet.red5pro_vcn_subnet_public.display_name
  stream_manager_ip                = local.autoscale ? var.load_balancer_reserved_ip_use_existing ? data.oci_core_public_ip.red5pro_reserved_ip[0].ip_address : oci_core_public_ip.red5pro_reserved_ip[0].ip_address : local.cluster ? oci_core_instance.red5pro_sm[0].public_ip : "null"
  ssh_private_key_path             = var.ssh_key_use_existing ? var.ssh_key_existing_private_key_path : local_file.red5pro_ssh_key_pem[0].filename
  ssh_public_key_path              = var.ssh_key_use_existing ? var.ssh_key_existing_public_key_path : local_file.red5pro_ssh_key_pub[0].filename
  ssh_private_key                  = var.ssh_key_use_existing ? file(var.ssh_key_existing_private_key_path) : tls_private_key.red5pro_ssh_key[0].private_key_pem
  ssh_public_key                   = var.ssh_key_use_existing ? file(var.ssh_key_existing_public_key_path) : tls_private_key.red5pro_ssh_key[0].public_key_openssh
  load_balancer_reserved_ip_id     = local.autoscale ? var.load_balancer_reserved_ip_use_existing ? data.oci_core_public_ip.red5pro_reserved_ip[0].id : oci_core_public_ip.red5pro_reserved_ip[0].id : null
  kafka_standalone_instance        = local.autoscale ? true : local.cluster && var.kafka_standalone_instance_create ? true : false
  kafka_ip                         = local.cluster_or_autoscale ? (var.kafka_public_ip ? (local.kafka_standalone_instance ? oci_core_instance.red5pro_kafka[0].public_ip : oci_core_instance.red5pro_sm[0].public_ip) : (local.kafka_standalone_instance ? oci_core_instance.red5pro_kafka[0].private_ip : oci_core_instance.red5pro_sm[0].private_ip)) : "null"
  kafka_on_sm_replicas             = local.kafka_standalone_instance ? 0 : 1
  kafka_ssl_keystore_key           = local.cluster_or_autoscale ? nonsensitive(join("\\\\n", split("\n", trimspace(tls_private_key.kafka_server_key[0].private_key_pem_pkcs8)))) : "null"
  kafka_ssl_truststore_cert        = local.cluster_or_autoscale ? nonsensitive(join("\\\\n", split("\n", tls_self_signed_cert.ca_cert[0].cert_pem))) : "null"
  kafka_ssl_keystore_cert_chain    = local.cluster_or_autoscale ? nonsensitive(join("\\\\n", split("\n", tls_locally_signed_cert.kafka_server_cert[0].cert_pem))) : "null"
  stream_manager_ssl               = local.autoscale ? "none" : var.https_ssl_certificate
  stream_manager_standalone        = local.autoscale ? false : true
  red5pro_node_image_name          = local.cluster_or_autoscale && var.node_image_create ? "${var.name}-node-image-${random_id.node_image_suffix[0].hex}" : ""
  red5pro_node_security_group_name = local.cluster_or_autoscale ? oci_core_network_security_group.red5pro_node_network_security_group[0].display_name : ""
  rabbitmq_create                  = local.cluster_or_autoscale && var.rabbitmq_create
  rabbitmq_node_count              = local.rabbitmq_create ? var.rabbitmq_mode == "cluster" ? 3 : 1 : 0
  rabbitmq_password                = local.rabbitmq_create ? var.rabbitmq_password != "" ? var.rabbitmq_password : random_password.rabbitmq_password[0].result : ""
  stream_manager_intent_password   = local.cluster_or_autoscale ? var.stream_manager_intent_password != "" ? var.stream_manager_intent_password : random_password.r5as_intent_password[0].result : ""
  # The Stream Proxy selects a node group by the letter at the end of its name, A first,
  # then B and so on, so with the proxy the name ends with A. Node group name is max 16 characters.
  node_group_name = local.stream_proxy_enable ? "${trimsuffix(substr(var.name, 0, 14), "-")}-A" : substr(var.name, 0, 16)
  # Stream Proxy runs in the Stream Manager compose stack, deployment type cluster only
  stream_proxy_enable = local.cluster && var.stream_proxy_enable
  # The public IP is used instead of stream_manager_public_hostname on purpose: nginx
  # inside the Stream Proxy resolves host names through public resolvers, which fails in
  # a VCN without outbound DNS. Traefik accepts the Stream Manager public IP as a host,
  # it is in the router rules together with TRAEFIK_HOST.
  stream_proxy_sm_url = "${local.stream_manager_ssl == "none" ? "http" : "https"}://${local.stream_manager_ip}"
  oci_cli_env = {
    OCI_CLI_USER                              = var.oracle_user_ocid
    OCI_CLI_FINGERPRINT                       = var.oracle_fingerprint
    OCI_CLI_TENANCY                           = var.oracle_tenancy_ocid
    OCI_CLI_REGION                            = var.oracle_region
    OCI_CLI_KEY_FILE                          = var.oracle_private_key_path
    OCI_CLI_SUPPRESS_FILE_PERMISSIONS_WARNING = "True"
  }
}

################################################################################
# SSH KEY PAIR
################################################################################

# SSH key pair generation
resource "tls_private_key" "red5pro_ssh_key" {
  count     = var.ssh_key_use_existing ? 0 : 1
  algorithm = "RSA"
  rsa_bits  = 4096
}

# Save SSH key pair files to local folder
resource "local_file" "red5pro_ssh_key_pem" {
  count           = var.ssh_key_use_existing ? 0 : 1
  filename        = "./ssh-key-${var.name}.pem"
  content         = tls_private_key.red5pro_ssh_key[0].private_key_pem
  file_permission = "0400"
}
resource "local_file" "red5pro_ssh_key_pub" {
  count    = var.ssh_key_use_existing ? 0 : 1
  filename = "./ssh-key-${var.name}.pub"
  content  = tls_private_key.red5pro_ssh_key[0].public_key_openssh
}

################################################################################
# Oracle Cloud Infrastructure
################################################################################

# Get latest Canonical Ubuntu image
data "oci_core_images" "ubuntu_image" {
  compartment_id   = var.oracle_compartment_id
  operating_system = "Canonical Ubuntu"
  filter {
    name   = "display_name"
    values = ["^Canonical-Ubuntu-${var.ubuntu_version}-([\\.0-9-]+)$"]
    regex  = true
  }
}

# Get List of Oracle cloud availability domains
data "oci_identity_availability_domains" "ads" {
  compartment_id = var.oracle_compartment_id
}

################################################################################
# Red5 Pro Standalone Server (OCI Instance)
################################################################################

resource "random_password" "ssl_password_red5pro_standalone" {
  count   = local.standalone && var.https_ssl_certificate != "none" ? 1 : 0
  length  = 16
  special = false
}

resource "oci_core_instance" "red5pro_standalone" {
  count               = local.standalone ? 1 : 0
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  compartment_id      = var.oracle_compartment_id
  shape               = var.standalone_red5pro_instance_type
  display_name        = "${var.name}-standalone-server"

  shape_config {
    ocpus         = var.standalone_red5pro_instance_ocpu
    memory_in_gbs = var.standalone_red5pro_instance_memory
  }

  source_details {
    source_id               = data.oci_core_images.ubuntu_image.images[0].id
    source_type             = "image"
    boot_volume_size_in_gbs = var.standalone_red5pro_instance_volume_size
  }

  create_vnic_details {
    assign_public_ip = true
    subnet_id        = local.subnet_id
    nsg_ids          = [oci_core_network_security_group.red5pro_standalone_network_security_group[0].id]
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }
  preserve_boot_volume = false

  lifecycle {
    ignore_changes = [source_details[0].source_id]
  }

  connection {
    host        = self.public_ip
    type        = "ssh"
    user        = "ubuntu"
    private_key = local.ssh_private_key
  }

  provisioner "file" {
    source      = "${abspath(path.module)}/red5pro-installer"
    destination = "/home/ubuntu"
  }

  provisioner "file" {
    source      = var.path_to_red5pro_build
    destination = "/home/ubuntu/red5pro-installer/${basename(var.path_to_red5pro_build)}"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo cloud-init status --wait",
      "sudo iptables -F",
      "sudo netfilter-persistent save",
      "export LICENSE_KEY='${var.red5pro_license_key}'",
      "export NODE_API_ENABLE='${var.red5pro_api_enable}'",
      "export NODE_API_KEY='${var.red5pro_api_key}'",
      "export NODE_INSPECTOR_ENABLE='${var.standalone_red5pro_inspector_enable}'",
      "export NODE_RESTREAMER_ENABLE='${var.standalone_red5pro_restreamer_enable}'",
      "export NODE_SOCIALPUSHER_ENABLE='${var.standalone_red5pro_socialpusher_enable}'",
      "export NODE_SUPPRESSOR_ENABLE='${var.standalone_red5pro_suppressor_enable}'",
      "export NODE_HLS_ENABLE='${var.standalone_red5pro_hls_enable}'",
      "export NODE_ROUND_TRIP_AUTH_ENABLE='${var.standalone_red5pro_round_trip_auth_enable}'",
      "export NODE_ROUND_TRIP_AUTH_HOST='${var.standalone_red5pro_round_trip_auth_host}'",
      "export NODE_ROUND_TRIP_AUTH_PORT='${var.standalone_red5pro_round_trip_auth_port}'",
      "export NODE_ROUND_TRIP_AUTH_PROTOCOL='${var.standalone_red5pro_round_trip_auth_protocol}'",
      "export NODE_ROUND_TRIP_AUTH_ENDPOINT_VALIDATE='${var.standalone_red5pro_round_trip_auth_endpoint_validate}'",
      "export NODE_ROUND_TRIP_AUTH_ENDPOINT_INVALIDATE='${var.standalone_red5pro_round_trip_auth_endpoint_invalidate}'",
      "cd /home/ubuntu/red5pro-installer/",
      "sudo chmod +x /home/ubuntu/red5pro-installer/*.sh",
      "sudo -E /home/ubuntu/red5pro-installer/r5p_install_server_basic.sh",
      "sudo -E /home/ubuntu/red5pro-installer/r5p_config_node_apps_plugins.sh",
      "sudo systemctl daemon-reload && sudo systemctl enable red5pro && sudo systemctl start red5pro",
      "sudo mkdir -p /usr/local/red5pro/certs",
      "echo '${try(file(var.https_ssl_certificate_cert_path), "")}' | sudo tee -a /usr/local/red5pro/certs/fullchain.pem >/dev/null",
      "echo '${try(file(var.https_ssl_certificate_key_path), "")}' | sudo tee -a /usr/local/red5pro/certs/privkey.pem >/dev/null",
      "export SSL='${var.https_ssl_certificate}'",
      "export SSL_DOMAIN='${var.https_ssl_certificate_domain_name}'",
      "export SSL_MAIL='${var.https_ssl_certificate_email}'",
      "export SSL_PASSWORD='${try(nonsensitive(random_password.ssl_password_red5pro_standalone[0].result), "")}'",
      "export SSL_CERT_PATH=/usr/local/red5pro/certs",
      "nohup sudo -E /home/ubuntu/red5pro-installer/r5p_ssl_check_install.sh >> /home/ubuntu/red5pro-installer/r5p_ssl_check_install.log &",
      "sleep 2"
    ]
  }
}

################################################################################
# Kafka keys and certificates
################################################################################

# Generate random admin usernames for Kafka cluster
resource "random_string" "kafka_admin_username" {
  count   = local.cluster_or_autoscale ? 1 : 0
  length  = 8
  special = false
  upper   = false
  lower   = true
  numeric = false
}

# Generate random client usernames for Kafka cluster
resource "random_string" "kafka_client_username" {
  count   = local.cluster_or_autoscale ? 1 : 0
  length  = 8
  special = false
  upper   = false
  lower   = true
  numeric = false
}

# Generate random IDs for Kafka cluster
resource "random_id" "kafka_cluster_id" {
  count       = local.cluster_or_autoscale ? 1 : 0
  byte_length = 16
}

# Generate random passwords for Kafka cluster
resource "random_id" "kafka_admin_password" {
  count       = local.cluster_or_autoscale ? 1 : 0
  byte_length = 16
}

# Generate random passwords for Kafka cluster
resource "random_id" "kafka_client_password" {
  count       = local.cluster_or_autoscale ? 1 : 0
  byte_length = 16
}

# Create private key for CA
resource "tls_private_key" "ca_private_key" {
  count     = local.cluster_or_autoscale ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

# Create private key for kafka server certificate 
resource "tls_private_key" "kafka_server_key" {
  count     = local.cluster_or_autoscale ? 1 : 0
  algorithm = "RSA"
  rsa_bits  = 4096
}

# Create self-signed certificate for CA
resource "tls_self_signed_cert" "ca_cert" {
  count           = local.cluster_or_autoscale ? 1 : 0
  private_key_pem = tls_private_key.ca_private_key[0].private_key_pem

  is_ca_certificate = true

  subject {
    country             = "US"
    common_name         = "Infrared5, Inc."
    organization        = "Red5"
    organizational_unit = "Red5 Root Certification Auhtority"
  }

  validity_period_hours = 87600 # 10 years

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "cert_signing",
    "crl_signing",
  ]
}

# Create CSR for server certificate 
resource "tls_cert_request" "kafka_server_csr" {
  count           = local.cluster_or_autoscale ? 1 : 0
  private_key_pem = tls_private_key.kafka_server_key[0].private_key_pem
  ip_addresses    = [local.kafka_ip]
  dns_names       = ["kafka0"]

  subject {
    country             = "US"
    common_name         = "Kafka server"
    organization        = "Infrared5, Inc."
    organizational_unit = "Development"
  }

  depends_on = [oci_core_instance.red5pro_sm, oci_core_instance.red5pro_kafka]
}

# Sign kafka server Certificate by Private CA 
resource "tls_locally_signed_cert" "kafka_server_cert" {
  count = local.cluster_or_autoscale ? 1 : 0
  # CSR by the development servers
  cert_request_pem = tls_cert_request.kafka_server_csr[0].cert_request_pem
  # CA Private key 
  ca_private_key_pem = tls_private_key.ca_private_key[0].private_key_pem
  # CA certificate
  ca_cert_pem = tls_self_signed_cert.ca_cert[0].cert_pem

  validity_period_hours = 365 * 24

  allowed_uses = [
    "digital_signature",
    "key_encipherment",
    "server_auth",
    "client_auth",
  ]
}

################################################################################
# Kafka server - (OCI Instance)
################################################################################
resource "oci_core_instance" "red5pro_kafka" {
  count               = local.kafka_standalone_instance ? 1 : 0
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  compartment_id      = var.oracle_compartment_id
  shape               = var.kafka_standalone_instance_type
  display_name        = "${var.name}-kafka"

  shape_config {
    ocpus         = var.kafka_standalone_instance_ocpu
    memory_in_gbs = var.kafka_standalone_instance_memory
  }

  source_details {
    source_id               = data.oci_core_images.ubuntu_image.images[0].id
    source_type             = "image"
    boot_volume_size_in_gbs = var.kafka_standalone_instance_volume_size
  }

  create_vnic_details {
    assign_public_ip = true
    subnet_id        = local.subnet_id
    nsg_ids          = [oci_core_network_security_group.red5pro_kafka_network_security_group[0].id]
  }

  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }

  preserve_boot_volume = false

  lifecycle {
    ignore_changes = [source_details[0].source_id]
  }
}

resource "null_resource" "red5pro_kafka" {
  count = local.kafka_standalone_instance ? 1 : 0

  connection {
    host        = oci_core_instance.red5pro_kafka[0].public_ip
    type        = "ssh"
    user        = "ubuntu"
    private_key = local.ssh_private_key
  }

  provisioner "file" {
    source      = "${abspath(path.module)}/red5pro-installer"
    destination = "/home/ubuntu"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo iptables -F",
      "sudo netfilter-persistent save",
      "sudo cloud-init status --wait",
      "echo 'ssl.keystore.key=${local.kafka_ssl_keystore_key}' | sudo tee -a /home/ubuntu/red5pro-installer/server.properties >/dev/null",
      "echo 'ssl.truststore.certificates=${local.kafka_ssl_truststore_cert}' | sudo tee -a /home/ubuntu/red5pro-installer/server.properties >/dev/null",
      "echo 'ssl.keystore.certificate.chain=${local.kafka_ssl_keystore_cert_chain}' | sudo tee -a /home/ubuntu/red5pro-installer/server.properties >/dev/null",
      "echo 'listener.name.broker.plain.sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username=\"${nonsensitive(random_string.kafka_admin_username[0].result)}\" password=\"${nonsensitive(random_id.kafka_admin_password[0].id)}\" user_${nonsensitive(random_string.kafka_admin_username[0].result)}=\"${nonsensitive(random_id.kafka_admin_password[0].id)}\" user_${nonsensitive(random_string.kafka_client_username[0].result)}=\"${nonsensitive(random_id.kafka_client_password[0].id)}\";' | sudo tee -a /home/ubuntu/red5pro-installer/server.properties >/dev/null",
      "echo 'listener.name.controller.plain.sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username=\"${nonsensitive(random_string.kafka_admin_username[0].result)}\" password=\"${nonsensitive(random_id.kafka_admin_password[0].id)}\" user_${nonsensitive(random_string.kafka_admin_username[0].result)}=\"${nonsensitive(random_id.kafka_admin_password[0].id)}\" user_${nonsensitive(random_string.kafka_client_username[0].result)}=\"${nonsensitive(random_id.kafka_client_password[0].id)}\";' | sudo tee -a /home/ubuntu/red5pro-installer/server.properties >/dev/null",
      "echo 'advertised.listeners=BROKER://${local.kafka_ip}:9092' | sudo tee -a /home/ubuntu/red5pro-installer/server.properties",
      "export KAFKA_ARCHIVE_URL='${var.kafka_standalone_instance_arhive_url}'",
      "export KAFKA_CLUSTER_ID='${random_id.kafka_cluster_id[0].b64_std}'",
      "cd /home/ubuntu/red5pro-installer/",
      "sudo chmod +x /home/ubuntu/red5pro-installer/*.sh",
      "sudo -E /home/ubuntu/red5pro-installer/r5p_kafka_install.sh",
    ]
  }

  depends_on = [tls_cert_request.kafka_server_csr]
}

################################################################################
# RabbitMQ servers - (OCI Instances)
################################################################################

resource "random_password" "rabbitmq_password" {
  count   = local.rabbitmq_create && var.rabbitmq_password == "" ? 1 : 0
  length  = 32
  special = false
}

resource "random_password" "rabbitmq_erlang_cookie" {
  count   = local.rabbitmq_create ? 1 : 0
  length  = 32
  special = false
  upper   = true
  lower   = false
  numeric = false
}

resource "oci_core_instance" "red5pro_rabbitmq" {
  count               = local.rabbitmq_node_count
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[count.index % length(data.oci_identity_availability_domains.ads.availability_domains)].name
  compartment_id      = var.oracle_compartment_id
  shape               = var.rabbitmq_instance_type
  display_name        = "${var.name}-rabbitmq-${count.index + 1}"

  shape_config {
    ocpus         = var.rabbitmq_instance_ocpu
    memory_in_gbs = var.rabbitmq_instance_memory
  }

  source_details {
    source_id               = data.oci_core_images.ubuntu_image.images[0].id
    source_type             = "image"
    boot_volume_size_in_gbs = var.rabbitmq_instance_volume_size
  }

  create_vnic_details {
    assign_public_ip = true
    subnet_id        = local.subnet_id
    nsg_ids          = [oci_core_network_security_group.red5pro_rabbitmq_network_security_group[0].id]
  }

  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }

  preserve_boot_volume = false

  lifecycle {
    ignore_changes = [source_details[0].source_id]
  }
}

resource "null_resource" "red5pro_rabbitmq" {
  count = local.rabbitmq_node_count

  connection {
    host        = oci_core_instance.red5pro_rabbitmq[count.index].public_ip
    type        = "ssh"
    user        = "ubuntu"
    private_key = local.ssh_private_key
  }

  provisioner "file" {
    source      = "${abspath(path.module)}/red5pro-installer"
    destination = "/home/ubuntu"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo iptables -F",
      "sudo netfilter-persistent save",
      "sudo cloud-init status --wait",
      "export RMQ_IMAGE='${var.rabbitmq_image}'",
      "export RMQ_USER='${var.rabbitmq_user}'",
      "export RMQ_PASSWORD='${nonsensitive(local.rabbitmq_password)}'",
      "export RMQ_ERLANG_COOKIE='${nonsensitive(random_password.rabbitmq_erlang_cookie[0].result)}'",
      "export RMQ_NODE_INDEX='${count.index + 1}'",
      "export RMQ_NODE_IPS='${join(",", oci_core_instance.red5pro_rabbitmq[*].private_ip)}'",
      "cd /home/ubuntu/red5pro-installer/",
      "sudo chmod +x /home/ubuntu/red5pro-installer/*.sh",
      "sudo -E /home/ubuntu/red5pro-installer/r5p_rabbitmq_install.sh",
    ]
  }
  depends_on = [oci_core_instance.red5pro_rabbitmq]
}

################################################################################
# Red5 Pro Stream Manager 2.0 - (OCI Instance)
################################################################################

# Generate random password for Red5 Pro Stream Manager 2.0 authentication
resource "random_password" "r5as_auth_secret" {
  count   = local.cluster_or_autoscale ? 1 : 0
  length  = 32
  special = false
}

# Generate the AS-Admin secrets store encryption key. as-admin/as-streams/as-proxy/as-terraform
# all need the same key to decrypt secrets from the shared Kafka-backed secret store.
resource "random_id" "r5as_secrets_key" {
  count       = local.cluster_or_autoscale ? 1 : 0
  byte_length = 32
}

resource "random_password" "r5as_intent_password" {
  count   = local.cluster_or_autoscale && var.stream_manager_intent_password == "" ? 1 : 0
  length  = 24
  special = false
}

# Stream Proxy configuration check, it is a separate resource so the errors are
# reported before anything is created
resource "terraform_data" "validate_stream_proxy" {
  count = var.stream_proxy_enable ? 1 : 0
  input = var.stream_proxy_version

  lifecycle {
    precondition {
      condition     = local.cluster
      error_message = "ERROR! stream_proxy_enable = true is supported only for type = cluster, current type is ${var.type}. The Stream Proxy runs on the Stream Manager instance and its RTMP, RTSP and SRT ports cannot be served by the load balancer of the autoscale deployment."
    }
    precondition {
      condition     = var.stream_proxy_version != ""
      error_message = "ERROR! Value in variable stream_proxy_version is required when stream_proxy_enable = true! Example: main.b41"
    }
  }
}

resource "oci_core_instance" "red5pro_sm" {
  count               = local.cluster_or_autoscale ? 1 : 0
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  compartment_id      = var.oracle_compartment_id
  shape               = var.stream_manager_instance_type
  display_name        = local.autoscale ? "${var.name}-sm2-image" : "${var.name}-sm2"

  shape_config {
    ocpus         = var.stream_manager_instance_ocpu
    memory_in_gbs = var.stream_manager_instance_memory
  }

  source_details {
    source_id               = data.oci_core_images.ubuntu_image.images[0].id
    source_type             = "image"
    boot_volume_size_in_gbs = var.stream_manager_instance_volume_size
  }

  create_vnic_details {
    assign_public_ip = true
    subnet_id        = local.subnet_id
    nsg_ids          = [oci_core_network_security_group.red5pro_stream_manager_network_security_group[0].id]
  }

  instance_options {
    are_legacy_imds_endpoints_disabled = true
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
    user_data = base64gzip(<<-EOF
          #!/bin/bash
          mkdir -p /usr/local/stream-manager/keys
          mkdir -p /usr/local/stream-manager/certs
          echo "${try(file(var.https_ssl_certificate_cert_path), "")}" > /usr/local/stream-manager/certs/cert.pem
          echo "${try(file(var.https_ssl_certificate_key_path), "")}" > /usr/local/stream-manager/certs/privkey.pem
          echo -n "${local.ssh_public_key}" > /usr/local/stream-manager/keys/red5pro_ssh_public_key.pub
          echo "${try(file(var.oracle_private_key_path), "")}" > /usr/local/stream-manager/keys/oracle_private_api_key.pem
          echo "${random_id.r5as_secrets_key[0].b64_std}" > /usr/local/stream-manager/keys/r5as-secrets.key
          chmod 400 /usr/local/stream-manager/keys/privkey.pem
          chmod 400 /usr/local/stream-manager/keys/oracle_private_api_key.pem
          chmod 400 /usr/local/stream-manager/keys/r5as-secrets.key
          ############################ .env file #########################################################
          cat >> /usr/local/stream-manager/.env <<- EOM
          KAFKA_CLUSTER_ID=${random_id.kafka_cluster_id[0].b64_std}
          KAFKA_ADMIN_USERNAME=${random_string.kafka_admin_username[0].result}
          KAFKA_ADMIN_PASSWORD=${random_id.kafka_admin_password[0].id}
          KAFKA_CLIENT_USERNAME=${random_string.kafka_client_username[0].result}
          KAFKA_CLIENT_PASSWORD=${random_id.kafka_client_password[0].id}
          R5AS_AUTH_SECRET=${random_password.r5as_auth_secret[0].result}
          R5AS_AUTH_USER=${var.stream_manager_auth_user}
          R5AS_AUTH_PASS=${var.stream_manager_auth_password}
          R5AS_PROXY_USER=${var.stream_manager_proxy_user}
          R5AS_PROXY_PASS=${var.stream_manager_proxy_password}
          R5AS_SPATIAL_USER=${var.stream_manager_spatial_user}
          R5AS_SPATIAL_PASS=${var.stream_manager_spatial_password}
          R5AS_CONFERENCE_SECRET=${random_id.r5as_conference_secret[0].hex}
          R5AS_NODE_API_ACCESS_TOKEN=${var.red5pro_api_key}
          CONTAINER_REGISTRY=${var.stream_manager_container_registry}
          AS_VERSION=${var.stream_manager_version}
          AS_TESTBED_VERSION=${var.stream_manager_testbed_version}
          TF_VAR_oci_tenancy_ocid=${var.oracle_tenancy_ocid}
          TF_VAR_oci_user_ocid=${var.oracle_user_ocid}
          TF_VAR_oci_compartment_id=${var.oracle_compartment_id}
          TF_VAR_oci_fingerprint=${var.oracle_fingerprint}
          TF_VAR_r5p_license_key=${var.red5pro_license_key}
          TRAEFIK_TLS_CHALLENGE=${local.stream_manager_ssl == "letsencrypt" ? "true" : "false"}
          TRAEFIK_SSL_EMAIL=${var.https_ssl_certificate_email}
          TRAEFIK_CMD=${local.stream_manager_ssl == "imported" ? "--providers.file.filename=/scripts/traefik.yaml" : ""}
        EOF
    )
  }
  preserve_boot_volume = false

  lifecycle {
    ignore_changes = [source_details[0].source_id]
  }
}

resource "null_resource" "red5pro_sm" {
  count = local.cluster_or_autoscale ? 1 : 0

  connection {
    host        = oci_core_instance.red5pro_sm[0].public_ip
    type        = "ssh"
    user        = "ubuntu"
    private_key = local.ssh_private_key
  }

  provisioner "file" {
    source      = "${abspath(path.module)}/red5pro-installer"
    destination = "/home/ubuntu"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo iptables -F",
      "sudo netfilter-persistent save",
      "sudo cloud-init status --wait",
      "echo 'KAFKA_SSL_KEYSTORE_KEY=${local.kafka_ssl_keystore_key}' | sudo tee -a /usr/local/stream-manager/.env >/dev/null",
      "echo 'KAFKA_SSL_TRUSTSTORE_CERTIFICATES=${local.kafka_ssl_truststore_cert}' | sudo tee -a /usr/local/stream-manager/.env >/dev/null",
      "echo 'KAFKA_SSL_KEYSTORE_CERTIFICATE_CHAIN=${local.kafka_ssl_keystore_cert_chain}' | sudo tee -a /usr/local/stream-manager/.env >/dev/null",
      "echo 'R5AS_INTENT_USER=${var.stream_manager_intent_user}' | sudo tee -a /usr/local/stream-manager/.env >/dev/null",
      "echo 'R5AS_INTENT_PASS=${nonsensitive(local.stream_manager_intent_password)}' | sudo tee -a /usr/local/stream-manager/.env >/dev/null",
      <<-EOT
      sudo tee -a /usr/local/stream-manager/.env <<'EOM'
      KAFKA_REPLICAS=${local.kafka_on_sm_replicas}
      KAFKA_IP=${local.kafka_ip}
      TRAEFIK_IP=${oci_core_instance.red5pro_sm[0].public_ip}
      TRAEFIK_HOST=${var.stream_manager_public_hostname}
      AS_ADMIN_UI_VERSION=${var.stream_manager_version}
      AS_ADMIN_UI_MAIN_REGION=${var.oracle_region}
      AS_ADMIN_UI_NODE_IMAGE_NAME=${local.red5pro_node_image_name}
      AS_ADMIN_UI_OCI_SUBNET=${local.subnet_name}
      AS_ADMIN_UI_OCI_SECURITY_GROUP=${local.red5pro_node_security_group_name}
      ${local.stream_proxy_enable ? "STREAM_PROXY_VERSION=${var.stream_proxy_version}\nR5SP_STREAM_MANAGER_URL=${local.stream_proxy_sm_url}" : ""}
      EOM
      EOT
      ,
      "export SM_SSL='${local.stream_manager_ssl}'",
      "export STREAM_PROXY_ENABLE='${local.stream_proxy_enable}'",
      "export SM_STANDALONE='${local.stream_manager_standalone}'",
      "export KAFKA_REPLICAS='${local.kafka_on_sm_replicas}'",
      "export CONTAINER_REGISTRY='${var.stream_manager_container_registry}'",
      "export CONTAINER_REGISTRY_USER='${var.stream_manager_container_registry_user}'",
      "export CONTAINER_REGISTRY_PASSWORD='${var.stream_manager_container_registry_password}'",
      "cd /home/ubuntu/red5pro-installer/",
      "sudo chmod +x /home/ubuntu/red5pro-installer/*.sh",
      "sudo -E /home/ubuntu/red5pro-installer/r5p_install_sm2_oci.sh",
    ]
  }
  depends_on = [tls_cert_request.kafka_server_csr, null_resource.red5pro_kafka]
  lifecycle {
    precondition {
      condition     = var.stream_manager_public_hostname != ""
      error_message = "ERROR! Value in variable stream_manager_public_hostname must be a valid FQDN! Example: sm.example.com"
    }
  }
}

################################################################################
# Red5 Pro Stream Manager Autoscaling (OCI Load Balancer + Autoscaling)
################################################################################
data "oci_core_public_ip" "red5pro_reserved_ip" {
  count      = local.autoscale && var.load_balancer_reserved_ip_use_existing ? 1 : 0
  ip_address = var.load_balancer_reserved_ip_existing
}

resource "oci_core_public_ip" "red5pro_reserved_ip" {
  count          = local.autoscale && var.load_balancer_reserved_ip_use_existing == false ? 1 : 0
  compartment_id = var.oracle_compartment_id
  lifetime       = "RESERVED"

  lifecycle {
    ignore_changes = [private_ip_id]
  }
}

resource "oci_load_balancer_load_balancer" "red5pro_lb" {
  count                      = local.autoscale ? 1 : 0
  display_name               = "${var.name}-sm2-lb"
  compartment_id             = var.oracle_compartment_id
  subnet_ids                 = [local.subnet_id]
  network_security_group_ids = [oci_core_network_security_group.red5pro_stream_manager_network_security_group[0].id]
  shape                      = "flexible"
  shape_details {
    maximum_bandwidth_in_mbps = 100
    minimum_bandwidth_in_mbps = 10
  }
  reserved_ips {
    id = local.load_balancer_reserved_ip_id
  }

  lifecycle {
    precondition {
      condition     = var.https_ssl_certificate != "letsencrypt"
      error_message = "ERROR! https_ssl_certificate=letsencrypt is not supported for type=autoscale - the OCI load balancer only gets an HTTPS listener and certificate when https_ssl_certificate=imported. Use imported or none."
    }
  }
}

resource "oci_load_balancer_backend_set" "red5pro_lb_backend_set" {
  count            = local.autoscale ? 1 : 0
  name             = "${var.name}-lb-set"
  load_balancer_id = oci_load_balancer_load_balancer.red5pro_lb[0].id
  policy           = "ROUND_ROBIN"

  health_checker {
    port        = "80"
    protocol    = "HTTP"
    return_code = 200
    url_path    = "/as/v1/admin/healthz"
  }
}

resource "oci_load_balancer_listener" "red5pro_lb_listener_http" {
  count                    = local.autoscale ? 1 : 0
  load_balancer_id         = oci_load_balancer_load_balancer.red5pro_lb[0].id
  name                     = "http"
  default_backend_set_name = oci_load_balancer_backend_set.red5pro_lb_backend_set[0].name
  port                     = 80
  protocol                 = "HTTP"

  connection_configuration {
    idle_timeout_in_seconds = "2"
  }
}

resource "oci_load_balancer_listener" "red5pro_lb_listener_https" {
  count                    = local.autoscale && var.https_ssl_certificate == "imported" ? 1 : 0
  load_balancer_id         = oci_load_balancer_load_balancer.red5pro_lb[0].id
  name                     = "https"
  default_backend_set_name = oci_load_balancer_backend_set.red5pro_lb_backend_set[0].name
  port                     = 443
  protocol                 = "HTTP"

  ssl_configuration {
    certificate_name        = oci_load_balancer_certificate.red5pro_lb_ssl_cert[0].certificate_name
    verify_peer_certificate = false
    cipher_suite_name       = var.lb_https_certificate_cipher_suite_name
    protocols               = ["TLSv1.2", "TLSv1.3"]
    server_order_preference = "ENABLED"
  }
}

# OCI LB SSL certificate
resource "oci_load_balancer_certificate" "red5pro_lb_ssl_cert" {
  count              = local.autoscale && var.https_ssl_certificate == "imported" ? 1 : 0
  load_balancer_id   = oci_load_balancer_load_balancer.red5pro_lb[0].id
  certificate_name   = "${var.name}-lb-cert"
  private_key        = file(var.https_ssl_certificate_key_path)
  public_certificate = file(var.https_ssl_certificate_cert_path)

  lifecycle {
    create_before_destroy = true
  }
}

# OCI SM AUTOSCALING
resource "oci_core_image" "red5pro_sm_image" {
  count          = local.autoscale ? 1 : 0
  compartment_id = var.oracle_compartment_id
  instance_id    = oci_core_instance.red5pro_sm[0].id
  display_name   = "${var.name}-stream-manager"
  depends_on     = [null_resource.red5pro_sm]
}

resource "oci_core_instance_configuration" "red5pro_instance_configuration" {
  count          = local.autoscale ? 1 : 0
  compartment_id = var.oracle_compartment_id
  display_name   = "${var.name}-sm-instance-cnf"

  instance_details {
    instance_type = "compute"

    launch_details {
      display_name   = "${var.name}-sm-instance-ld"
      compartment_id = var.oracle_compartment_id
      shape          = var.stream_manager_instance_type

      create_vnic_details {
        subnet_id        = local.subnet_id
        display_name     = "${var.name}-sm-instance"
        assign_public_ip = true
        nsg_ids          = [oci_core_network_security_group.red5pro_stream_manager_network_security_group[0].id]
      }

      shape_config {
        ocpus         = var.stream_manager_instance_ocpu
        memory_in_gbs = var.stream_manager_instance_memory
      }

      source_details {
        source_type = "image"
        image_id    = oci_core_image.red5pro_sm_image[0].id
      }

      instance_options {
        are_legacy_imds_endpoints_disabled = true
      }

      metadata = {
        ssh_authorized_keys = local.ssh_public_key
        user_data = base64encode(<<-EOF
                #!/bin/bash
            
                # Get hostname and extract instance number
                HOSTNAME=$(hostname)
                # Extract instance number from hostname (e.g., "name-sm2-1" -> "1")
                INSTANCE_NUMBER=$(echo $HOSTNAME | sed 's/.*-sm2-//')

                # Append the R5AS_GROUP_INSTANCE_ID to the .env file
                echo "R5AS_GROUP_INSTANCE_ID=$INSTANCE_NUMBER" >> /usr/local/stream-manager/.env

                # Start SM2.0 service
                systemctl enable sm.service
                systemctl start sm.service
            EOF
        )
      }
    }
  }

  lifecycle {
    ignore_changes = [instance_details[0].launch_details[0].instance_options]
  }
}

resource "oci_core_instance_pool" "red5pro_instance_pool" {
  count                           = local.autoscale ? 1 : 0
  compartment_id                  = var.oracle_compartment_id
  instance_configuration_id       = oci_core_instance_configuration.red5pro_instance_configuration[0].id
  size                            = 1
  state                           = "RUNNING"
  display_name                    = "${var.name}-sm2-pool"
  instance_display_name_formatter = "${var.name}-sm2-$${launchCount}"

  placement_configurations {
    availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
    primary_subnet_id   = local.subnet_id
  }

  load_balancers {
    backend_set_name = oci_load_balancer_backend_set.red5pro_lb_backend_set[0].name
    load_balancer_id = oci_load_balancer_load_balancer.red5pro_lb[0].id
    port             = 80
    vnic_selection   = "primaryvnic"
  }
}

resource "oci_autoscaling_auto_scaling_configuration" "red5pro_autoscaling_configuration" {
  count                = local.autoscale ? 1 : 0
  compartment_id       = var.oracle_compartment_id
  cool_down_in_seconds = "300"
  display_name         = "${var.name}-autoscale-cnf"
  is_enabled           = "true"

  policies {
    capacity {
      initial = var.stream_manager_autoscaling_desired_capacity
      max     = var.stream_manager_autoscaling_maximum_capacity
      min     = var.stream_manager_autoscaling_minimum_capacity
    }

    display_name = "${var.name}-autoscale-policy"
    policy_type  = "threshold"

    rules {
      action {
        type  = "CHANGE_COUNT_BY"
        value = "1"
      }

      display_name = "${var.name}-autoscale-out-rule"

      metric {
        metric_type = "CPU_UTILIZATION"

        threshold {
          operator = "GT"
          value    = "80"
        }
      }
    }

    rules {
      action {
        type  = "CHANGE_COUNT_BY"
        value = "-1"
      }

      display_name = "${var.name}-autoscale-in-rule"

      metric {
        metric_type = "CPU_UTILIZATION"

        threshold {
          operator = "LT"
          value    = "1"
        }
      }
    }
  }

  auto_scaling_resources {
    id   = oci_core_instance_pool.red5pro_instance_pool[0].id
    type = "instancePool"
  }
}

################################################################################
# Red5 Pro Autoscaling Node - Origin/Edge/Transcoders/Relay (OCI Instance)
################################################################################

# Node instance for OCI Custom Image
resource "oci_core_instance" "red5pro_node" {
  count               = (local.cluster_or_autoscale || local.vcn) && var.node_image_create ? 1 : 0
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  compartment_id      = var.oracle_compartment_id
  shape               = var.node_image_instance_type
  display_name        = "${var.name}-node-image"

  shape_config {
    ocpus         = var.node_image_instance_ocpu
    memory_in_gbs = var.node_image_instance_memory
  }

  source_details {
    source_id               = data.oci_core_images.ubuntu_image.images[0].id
    source_type             = "image"
    boot_volume_size_in_gbs = var.node_image_instance_volume_size
  }

  create_vnic_details {
    assign_public_ip = true
    subnet_id        = local.subnet_id
    nsg_ids          = [oci_core_network_security_group.red5pro_node_network_security_group[0].id]
  }

  metadata = {
    ssh_authorized_keys = local.ssh_public_key
  }
  preserve_boot_volume = false

  lifecycle {
    ignore_changes = [source_details[0].source_id]
  }

  connection {
    host        = self.public_ip
    type        = "ssh"
    user        = "ubuntu"
    private_key = local.ssh_private_key
  }

  provisioner "file" {
    source      = "${abspath(path.module)}/red5pro-installer"
    destination = "/home/ubuntu"
  }

  provisioner "file" {
    source      = var.path_to_red5pro_build
    destination = "/home/ubuntu/red5pro-installer/${basename(var.path_to_red5pro_build)}"
  }

  provisioner "remote-exec" {
    inline = [
      "sudo cloud-init status --wait",
      "sudo iptables -F",
      "sudo netfilter-persistent save",
      "export LICENSE_KEY='${var.red5pro_license_key}'",
      "export NODE_API_ENABLE='${var.red5pro_api_enable}'",
      "export NODE_API_KEY='${var.red5pro_api_key}'",
      "cd /home/ubuntu/red5pro-installer/",
      "sudo chmod +x /home/ubuntu/red5pro-installer/*.sh",
      "sudo -E /home/ubuntu/red5pro-installer/r5p_install_server_basic.sh",
      "sudo -E /home/ubuntu/red5pro-installer/r5p_config_node.sh",
    ]
  }
}

####################################################################################################
# Red5 Pro Autoscaling Nodes create images - Origin/Edge/Transcoders/Relay (OCI Custom Images)
####################################################################################################

resource "random_id" "r5as_conference_secret" {
  count       = local.cluster_or_autoscale ? 1 : 0
  byte_length = 16
}

resource "random_id" "node_image_suffix" {
  count       = local.cluster_or_autoscale && var.node_image_create ? 1 : 0
  byte_length = 4
}

# Node - Create image (OCI Custom Images)
resource "oci_core_image" "red5pro_node_image" {
  count          = (local.cluster_or_autoscale || local.vcn) && var.node_image_create ? 1 : 0
  compartment_id = var.oracle_compartment_id
  instance_id    = oci_core_instance.red5pro_node[0].id
  display_name   = local.red5pro_node_image_name
  depends_on     = [oci_core_instance.red5pro_node]
  lifecycle {
    ignore_changes = [display_name]
  }
}

################################################################################
# Stop instances which used for creating OCI custom images (OCI CLI)
################################################################################
# Stream Manager autoscaling - Stop Stream Manager instance using OCI CLI
resource "null_resource" "stop_stream_manager" {
  count = local.autoscale ? 1 : 0
  provisioner "local-exec" {
    command     = "oci compute instance action --action STOP --instance-id ${oci_core_instance.red5pro_sm[0].id}"
    environment = local.oci_cli_env
  }
  depends_on = [oci_core_image.red5pro_sm_image[0]]
}

# Stop Node instance using OCI CLI
resource "null_resource" "stop_node" {
  count = var.node_image_stop_instance ? (local.cluster_or_autoscale || local.vcn) && var.node_image_create ? 1 : 0 : 0
  provisioner "local-exec" {
    command     = "oci compute instance action --action STOP --instance-id ${oci_core_instance.red5pro_node[0].id}"
    environment = local.oci_cli_env
  }
  depends_on = [oci_core_image.red5pro_node_image[0]]
}

################################################################################
# Create/Delete node group (Stream Manager API)
################################################################################
resource "time_sleep" "wait_for_delete_nodegroup" {
  count = local.cluster_or_autoscale && var.node_group_create ? 1 : 0
  depends_on = [
    null_resource.red5pro_sm[0],
    null_resource.red5pro_kafka[0],
    oci_core_instance.red5pro_sm[0],
    oci_core_instance.red5pro_kafka[0],
    oci_load_balancer_load_balancer.red5pro_lb[0],
    oci_core_instance_pool.red5pro_instance_pool[0],
    oci_core_network_security_group.red5pro_stream_manager_network_security_group[0],
    oci_core_network_security_group_security_rule.red5pro_stream_manager_nsg_security_rule_ingress[0],
    oci_core_network_security_group.red5pro_kafka_network_security_group[0],
    oci_core_network_security_group_security_rule.red5pro_kafka_nsg_security_rule_ingress[0],
    oci_core_network_security_group_security_rule.red5pro_kafka_nsg_security_rule_ingress[1],
    oci_core_route_table_attachment.red5pro_route_table_attachment,
    oci_core_vcn.red5pro_vcn,
    oci_core_network_security_group.red5pro_node_network_security_group[0],
  ]
  destroy_duration = "120s"
}

resource "null_resource" "node_group" {
  count = local.cluster_or_autoscale && var.node_group_create ? 1 : 0
  triggers = {
    trigger_name   = "node-group-trigger"
    SM_IP          = local.stream_manager_ip
    R5AS_AUTH_USER = var.stream_manager_auth_user
    R5AS_AUTH_PASS = var.stream_manager_auth_password
  }
  provisioner "local-exec" {
    when    = create
    command = "bash ${abspath(path.module)}/red5pro-installer/r5p_create_node_group.sh"
    environment = {
      SM_IP                                          = local.stream_manager_ip
      NODE_GROUP_NAME                                = local.node_group_name
      R5AS_AUTH_USER                                 = var.stream_manager_auth_user
      R5AS_AUTH_PASS                                 = var.stream_manager_auth_password
      NODE_GROUP_CLOUD_PLATFORM                      = "OCI"
      NODE_GROUP_REGIONS                             = var.oracle_region
      NODE_GROUP_ENVIRONMENT                         = var.name
      NODE_GROUP_SUBNET_NAME                         = local.subnet_name
      NODE_GROUP_SECURITY_GROUP_NAME                 = oci_core_network_security_group.red5pro_node_network_security_group[0].display_name
      NODE_GROUP_IMAGE_NAME                          = oci_core_image.red5pro_node_image[0].display_name
      NODE_GROUP_ORIGINS_MIN                         = var.node_group_origins_min
      NODE_GROUP_ORIGINS_MAX                         = var.node_group_origins_max
      NODE_GROUP_ORIGIN_INSTANCE_TYPE                = var.node_group_origins_instance_type
      NODE_GROUP_ORIGIN_VOLUME_SIZE                  = var.node_group_origins_volume_size
      NODE_GROUP_EDGES_MIN                           = var.node_group_edges_min
      NODE_GROUP_EDGES_MAX                           = var.node_group_edges_max
      NODE_GROUP_EDGE_INSTANCE_TYPE                  = var.node_group_edges_instance_type
      NODE_GROUP_EDGE_VOLUME_SIZE                    = var.node_group_edges_volume_size
      NODE_GROUP_TRANSCODERS_MIN                     = var.node_group_transcoders_min
      NODE_GROUP_TRANSCODERS_MAX                     = var.node_group_transcoders_max
      NODE_GROUP_TRANSCODER_INSTANCE_TYPE            = var.node_group_transcoders_instance_type
      NODE_GROUP_TRANSCODER_VOLUME_SIZE              = var.node_group_transcoders_volume_size
      NODE_GROUP_RELAYS_MIN                          = var.node_group_relays_min
      NODE_GROUP_RELAYS_MAX                          = var.node_group_relays_max
      NODE_GROUP_RELAY_INSTANCE_TYPE                 = var.node_group_relays_instance_type
      NODE_GROUP_RELAY_VOLUME_SIZE                   = var.node_group_relays_volume_size
      NODE_GROUP_ROUND_TRIP_AUTH_ENABLE              = var.node_config_round_trip_auth.enable
      NODE_GROUP_ROUNT_TRIP_AUTH_TARGET_NODES        = join(",", var.node_config_round_trip_auth.target_nodes)
      NODE_GROUP_ROUND_TRIP_AUTH_HOST                = var.node_config_round_trip_auth.auth_host
      NODE_GROUP_ROUND_TRIP_AUTH_PORT                = var.node_config_round_trip_auth.auth_port
      NODE_GROUP_ROUND_TRIP_AUTH_PROTOCOL            = var.node_config_round_trip_auth.auth_protocol
      NODE_GROUP_ROUND_TRIP_AUTH_ENDPOINT_VALIDATE   = var.node_config_round_trip_auth.auth_endpoint_validate
      NODE_GROUP_ROUND_TRIP_AUTH_ENDPOINT_INVALIDATE = var.node_config_round_trip_auth.auth_endpoint_invalidate
      NODE_GROUP_WEBHOOK_ENABLE                      = var.node_config_webhooks.enable
      NODE_GROUP_WEBHOOK_TARGET_NODES                = join(",", var.node_config_webhooks.target_nodes)
      NODE_GROUP_WEBHOOK_ENDPOINT                    = var.node_config_webhooks.webhook_endpoint
      NODE_GROUP_SOCIAL_PUSHER_ENABLE                = var.node_config_social_pusher.enable
      NODE_GROUP_SOCIAL_PUSHER_TARGET_NODES          = join(",", var.node_config_social_pusher.target_nodes)
    }
  }

  provisioner "local-exec" {
    when    = destroy
    command = "bash ${abspath(path.module)}/red5pro-installer/r5p_delete_node_group.sh '${self.triggers.SM_IP}' '${self.triggers.R5AS_AUTH_USER}' '${self.triggers.R5AS_AUTH_PASS}'"
  }

  depends_on = [time_sleep.wait_for_delete_nodegroup[0]]

  lifecycle {
    precondition {
      condition     = var.node_image_create == true
      error_message = "ERROR! Node group creation requires the creation of a Node image for the node group. Please set the 'node_image_create' variable to 'true' and re-run the Terraform apply."
    }
  }
}
