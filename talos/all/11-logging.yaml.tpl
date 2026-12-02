# yaml-language-server: $schema=https://raw.githubusercontent.com/siderolabs/talos/v1.14.0/pkg/machinery/config/schemas/config.schema.json
# Service logs to the otel collector (otel-talos Service, pinned ClusterIP).
# Kernel logs: talos/node/*/*-kmsg-log.yaml, one port per node because they carry no hostname.
machine:
  logging:
    destinations:
      - endpoint: tcp://10.43.0.50:6050/
        format: json_lines
        extraTags:
          hostname: {{ .Node.Host }}
