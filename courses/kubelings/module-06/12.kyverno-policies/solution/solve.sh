kubectl apply -f - <<'EOF'
apiVersion: kyverno.io/v1
kind: ClusterPolicy
metadata:
  name: pod-guardrails
spec:
  validationFailureAction: Enforce
  background: false
  rules:
    - name: add-default-app-label
      match:
        any:
          - resources:
              kinds: ["Pod"]
              namespaces: ["kubelings"]
      mutate:
        patchStrategicMerge:
          metadata:
            labels:
              +(app): unlabeled
    - name: deny-latest-tag
      match:
        any:
          - resources:
              kinds: ["Pod"]
              namespaces: ["kubelings"]
      validate:
        message: "images must pin a tag — :latest is a mutable pointer"
        pattern:
          spec:
            containers:
              - image: "!*:latest"
EOF
