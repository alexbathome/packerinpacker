# packerinpacker 

Bazel rules for executing steps within a remote VM. 

## Why 

We want to build machine images with Bazel, however RBE systems typically don't allow for usernamespaces, which makes chroot-based build tools near impossible to use.

However, there is a solution, we can wrap Packer up such that we :
1. Spin up a remote VM with the necessary dependencies
2. Run packer from _inside_ this VM such that we can pass through the necessary build steps. 