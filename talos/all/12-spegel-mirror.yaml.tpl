# Talos 1.15 deletes mirror files it did not create in /etc/cri/conf.d/hosts,
# so the spegel mirror is set here and spegel does not write its own (spegel-org/spegel#1652).
apiVersion: v1alpha1
kind: RegistryMirrorConfig
name: "*"
endpoints:
  - url: http://{{ .Node.IP }}:30021
