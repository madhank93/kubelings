kubectl apply -f - <<'EOF'
apiVersion: templates.gatekeeper.sh/v1
kind: ConstraintTemplate
metadata:
  name: k8sdenylatest
spec:
  crd:
    spec:
      names:
        kind: K8sDenyLatest
  targets:
    - target: admission.k8s.gatekeeper.sh
      rego: |
        package k8sdenylatest

        violation[{"msg": msg}] {
          some c
          image := input.review.object.spec.containers[c].image
          endswith(image, ":latest")
          msg := sprintf("container image %v uses the :latest tag — pin a version", [image])
        }
EOF
