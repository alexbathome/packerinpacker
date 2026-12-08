# Kernel module signing (not implemented yet)

Status: notes only. DKMS output is currently unsigned.

## Requirements

- Modules built by `dkms_build` must be signed for Secure Boot.
- DKMS builds are slow, so their outputs **must** stay cacheable.
- The private key must never be an action input, an env var in the action
  key, or fetched by a repository rule: with RBE, inputs land in the CAS;
  `--action_env` values are part of the action key and show up in BEP logs;
  repository rules write to the repository cache.

## Design: sign in a separate action

```
dkms_build  (slow, minutes)                 sign_modules  (fast, seconds)
  inputs: chroot debs, dkms debs,     ──►     inputs: unsigned .ko tarball,
          kernel headers, scripts,                    PUBLIC cert / key id+version
          VM image                            secret: fetched at execution time
  output: unsigned .ko tarball                output: signed (+ compressed) .ko tarball
  cached                                      cached
```

- **Signed outputs are safe to cache**: a signed module contains the module and
  a signature, both public.
- **Cache key = public cert (or KMS key ARN + version)**, not the private key.
  Rotating the key changes the cert, re-runs only `sign_modules`; the DKMS build
  stays cached because it never depended on the key.
- **Secret at execution time**: run `sign_modules` on the build agent
  (`no-remote-exec`; outputs still go to the remote cache) and authenticate to
  the signer with the agent's ambient identity (EC2 instance role via IMDS),
  which is not part of the action key.
- **Prefer a remote signer** (AWS KMS asymmetric key, CloudHSM, Vault transit):
  the private key never leaves it.
- **Deterministic signatures**: RSA PKCS#1 v1.5 re-signs to identical bytes, so
  outputs stay reproducible and downstream actions keep hitting the cache.
  ECDSA works but changes bytes on every re-sign.

## Implementation notes

- **Sign before compressing.** Signatures cover the uncompressed `.ko`.
  `dkms_build` should emit uncompressed modules; compression (`xz` with fixed
  settings, deterministic) moves into/after `sign_modules`.
- Module signature format: `<module><PKCS#7 detached sig><struct module_signature><"~Module signature appended~\n">`.
  `sign-file` uses CMS without signed attributes, so the signature is over the
  module digest.
- Options for the signer:
  1. Small Go tool (built by Bazel) that builds the PKCS#7 and calls KMS `Sign`
     directly. No OpenSSL / PKCS#11 on the agent; runs anywhere.
  2. The kernel's `sign-file` (from `linux-headers`/`linux-kbuild`) with a
     PKCS#11 provider for KMS (e.g. aws-kms-pkcs11). More moving parts.
- Test with a local throwaway key and verify signatures (e.g. `modinfo` signer
  fields, or loading in a VM booted with `module.sig_enforce=1`).

## Open questions

- Where does the key live: AWS KMS, CloudHSM, Vault?
- How is the cert trusted on targets: UEFI db, or MOK enrolled via shim? Is it
  baked into the images we build? The cert passed to `sign_modules` must be the
  enrolled one.
