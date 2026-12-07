persiapan
- cd bin
- sh download.sh untuk mendownload semua tools yang dibutuhkan
- source set.sh untuk mengeset PATH


menginstall cluster kind
- cd setup-cluster/kind
- edit cluster-config.yaml
- jalankan script 1-create-cluster.sh untuk membuat cluster
- jalankan script 2-set-config.sh untuk mendapatkan kubeconfig 
- jalankan script 3-install-ingress.sh untuk memasang ingress (traffic controller dan reverse proxy)
- jalankan script 4-cek-ingress.sh untuk melakukan checking pada setup ingress sebelumnya (butuh menunggu)


menginstall kluster k3s
#make sure bash and tmux
- cd setup-cluster/k3s-cluster
- ./01-setup.sh
- cd _k3s
- source /start.sh to start
- ./stop.sh to stop
- wait until control plane showed
- to show the status, attach to console using tmux -S ./tmux-server at -t0


menjalankan visualizer
- cd setup-cluster/visualizer
- make sure you have set KUBECONFIG (cek via echo $KUBECONFIG)
- ./start.sh
- cek console sudo tmux -S tmux-octant at -t0
- cek dengan browser pada port <ip>:22222
