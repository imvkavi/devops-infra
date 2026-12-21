# steps to install prometheus and grafana

1. add helm repo
   helm repo add prometheus-community \
   https://prometheus-community.github.io/helm-charts

   helm repo update

2. install kube-prometheus-stack

    helm upgrade --install monitoring \
    prometheus-community/kube-prometheus-stack \
    --namespace monitoring \
    --create-namespace

   # NOTES:
    Check its status by running:
    kubectl --namespace monitoring get pods -l "release=monitoring"

    Get Grafana 'admin' user password by running:

    kubectl --namespace monitoring get secrets monitoring-grafana -o jsonpath="{.data.admin-password}" | base64 -d ; echo

    Access Grafana local instance:

    export POD_NAME=$(kubectl --namespace monitoring get pod -l "app.kubernetes.io/name=grafana,app.kubernetes.io/instance=monitoring" -oname)
    kubectl --namespace monitoring port-forward $POD_NAME 3000

    Get your grafana admin user password by running:

    kubectl get secret --namespace monitoring -l app.kubernetes.io/component=admin-secret -o jsonpath="{.items[0].data.admin-password}" | base64 --decode ; echo

3. access Grafan UI (port forwarding)
   kubectl port-forward \
  svc/monitoring-grafana \
  3000:80 -n monitoring

  get password using 
  kubectl get secret monitoring-grafana \
  -n monitoring \
  -o jsonpath="{.data.admin-password}" | base64 -d

  user : admin 

