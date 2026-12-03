#!/bin/bash
set -eux # Exit immediately if a command fails and print each command before execution.

# Update the system packages to the latest version
yum update -y

# Install required dependencies:
# - wget & curl: Download files from the web
# - awscli: AWS command-line tool
# - xfsprogs: Tools for working with XFS filesystems (for EBS volume)
# - java-21-amazon-corretto: Java runtime required for Jenkins
yum install -y wget curl awscli xfsprogs java-21-amazon-corretto fontconfig htop git --allowerasing

# Add the Jenkins repository to the system
wget -O /etc/yum.repos.d/jenkins.repo https://pkg.jenkins.io/rpm-stable/jenkins.repo
rpm --import https://pkg.jenkins.io/rpm-stable/repodata/repomd.xml.key

yum upgrade -y # Upgrade all packages to the latest version

yum install -y jenkins-${jenkins_version}

DEVICE="/dev/sdf"                  # The device name where the EBS volume is attached
REAL_DEVICE=$(readlink -f $DEVICE) # Get the real device name (e.g., /dev/xvdf)
MOUNT_POINT="/var/lib/jenkins"     # Directory where Jenkins data will be stored
HEAPDUMP_DIR="/var/lib/jenkins-heapdump" # On the root volume: keeps dumps out of JENKINS_HOME and its snapshots

# Check if the volume is empty (unformatted), then format it with XFS
if [ "$(file -s $REAL_DEVICE | grep -E 'data$' || true)" != "" ]; then
  mkfs.xfs $DEVICE
fi

# Create the mount directory if it doesn't exist
mkdir -p $MOUNT_POINT
mkdir -p $HEAPDUMP_DIR

# Mount the volume to the Jenkins data directory
mount $DEVICE $MOUNT_POINT

# Persist the mount configuration in /etc/fstab to ensure it mounts automatically on reboot
echo "$DEVICE $MOUNT_POINT xfs defaults 0 0" >>/etc/fstab

# Set the correct ownership for the Jenkins service
chown -R jenkins:jenkins $MOUNT_POINT $HEAPDUMP_DIR

# Customize the Jenkins service configuration
JENKINS_SERVICE_OVERRIDE_FOLDER="/usr/lib/systemd/system/jenkins.service.d"
mkdir -p $JENKINS_SERVICE_OVERRIDE_FOLDER
touch $JENKINS_SERVICE_OVERRIDE_FOLDER/override.conf

# Add JVM configuration options to the Jenkins service
cat <<EOF >"$JENKINS_SERVICE_OVERRIDE_FOLDER/override.conf"
[Unit]
Description=FOLIO CI Jenkins Controller

[Service]
# Add JVM configuration options
Environment="JAVA_OPTS=\
-Djava.awt.headless=true \
-Xms4096m \
-Xmx8192m \
-XX:+UseG1GC \
-XX:+ParallelRefProcEnabled \
-XX:+UseStringDeduplication \
-XX:+ExplicitGCInvokesConcurrent \
-XX:+HeapDumpOnOutOfMemoryError \
-XX:HeapDumpPath=$HEAPDUMP_DIR/ \
-XX:+AlwaysPreTouch"
EOF

# Reload the systemd configuration
systemctl daemon-reload

# Enable Jenkins service to start on boot
systemctl enable jenkins

# Start the Jenkins service
systemctl start jenkins

echo "Jenkins setup complete!"
