apiVersion: v1alpha1
kind: KubeAuthenticationConfig
configuration:
  # The patch replaces the whole block, so this repeats the Talos default.
  anonymous:
    enabled: true
    conditions:
      - path: /livez
      - path: /readyz
      - path: /healthz
  jwt:
    # Pocket ID users sign in with kubelogin (kubectl oidc-login).
    - issuer:
        url: {{ .Data.oidcIssuerUrl }}
        # Must equal the clientID of the kubernetes PocketIDOIDCClient.
        audiences:
          - kubernetes
      claimMappings:
        # The prefix keeps Pocket ID names apart from system: users and groups.
        username:
          claim: preferred_username
          prefix: "oidc:"
        groups:
          claim: groups
          prefix: "oidc:"
        uid:
          claim: sub
