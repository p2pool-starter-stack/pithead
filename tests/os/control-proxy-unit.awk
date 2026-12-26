/^ContainerName=/ { container++; print "ContainerName=" name; next }
/^Image=/ { images++; print "Image=" image; next }
/^Network=/ { networks++; print "Network=" network; next }
/^Environment=/ { envs++; print; next }
/^PublishPort=.*:12376:2375$/ { publish++; print "PublishPort=127.0.0.1:" port ":2375"; next }
/^PublishPort=/ { invalid++; next }
{ print }
END {
    if (invalid || container != 1 || images != 1 || networks != 1 || envs != 1 || publish != 1) {
        print "control-proxy fixture resource rewrite refused renderer drift" > "/dev/stderr"
        exit 1
    }
}