"(version 1)"
"(deny default)"
"(allow sysctl-read (sysctl-name-prefix \"hw.\") (sysctl-name \"kern.hv_vmm_present\") (sysctl-name \"kern.osversion\") (sysctl-name \"kern.osproductversion\"))"
/* the system's own code and codecs, nothing of anyone's */
"(allow file-read* (subpath \"/System/Library\") (subpath \"/System/Cryptexes\") (subpath \"/System/Volumes/Preboot/Cryptexes\") (subpath \"/usr/lib\") (literal \"/dev/null\"))"
"(allow file-read-metadata (literal \"/System\"))"
/* pictures live in shared memory, and the Mac's video engine works on them */
"(allow iokit-open (iokit-user-client-class \"IOSurfaceRootUserClient\"))"
"(allow mach-lookup (global-name \"com.apple.coremedia.videodecoder\") (global-name \"com.apple.coremedia.videoencoder\"))"
