cosign verify gcr.io/distroless/static:latest \
  --certificate-oidc-issuer https://accounts.google.com \
  --certificate-identity keyless@distroless.iam.gserviceaccount.com \
  -o json 2>/dev/null \
  | grep -o '"docker-manifest-digest":"sha256:[a-f0-9]*"' | head -1 | grep -o 'sha256:[a-f0-9]*' \
  > /tmp/kubelings-cosign/verified-digest.txt
