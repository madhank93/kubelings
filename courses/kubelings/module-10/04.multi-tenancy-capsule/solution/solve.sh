kubectl patch tenant team-alpha --type=merge \
  -p '{"spec":{"namespaceOptions":{"quota":3}}}'
kubectl create ns alpha-dev --as=alice --as-group=projectcapsule.dev
