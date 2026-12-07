- make sure bash and tmux
- make sure you have KUBECONFIG pointed to _k3s
- make sure you can run kubectl get nodes

- ./01-setup.sh
- cd _k3s
- source ./start.sh to start
- ./stop.sh to stop
- wait until control plane showed
- attach to console using tmux -S ./tmux-server at -t0
- to see the octant tmux -S ./tmux-octant at -t0



to make a pc join the cluster make sure to get the token from the server
sudo cat _k3s/data/server/node-token

- ./02-join.sh
- cd _k3s-agent
- source ./start.sh to start
- ./stop.sh to stop


if something wrong the gpu detection on k3s agent
delete the node, rerun 02-join.sh and join it again.
