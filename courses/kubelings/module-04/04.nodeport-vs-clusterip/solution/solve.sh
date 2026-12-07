kubectl -n kubelings patch svc demo --type=merge -p '
spec:
  type: NodePort
  ports:
    - port: 80
      targetPort: 80
      nodePort: 30080
'
