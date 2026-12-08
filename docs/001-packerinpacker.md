# packerinpacker 

Bazel rules for building artifacts that typically require chroot environments. 

## Goal 

Using `rules_distroless` for packages, and packer as a build environment, wrap up an entire VM build, breaking out lengthy build pieces such that they can leverage the bazel cache effectively.
