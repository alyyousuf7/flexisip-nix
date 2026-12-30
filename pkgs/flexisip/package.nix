{
  lib,
  stdenv,
  fetchFromGitHub,
  fetchFromGitLab,
  boost,
  cmake,
  cpp-jwt,
  doxygen,
  gsm,
  hiredis,
  jsoncpp,
  libmysqlclient,
  libopus,
  libpq,
  libvpx,
  libxml2,
  net-snmp,
  nghttp2,
  ninja,
  nlohmann_json,
  openssl,
  perl,
  pkg-config,
  python3,
  speex,
  speexdsp,
  sqlite,
  systemdLibs,
  versionCheckHook,
  xercesc,
  yasm,
  zlib,

  withB2bua ? true,
  withExternalAuth ? true,
  withOpenIdConnect ? true,
  withPostgresql ? true,
  withPresence ? true,
  withRegevent ? true,
  withSnmp ? true,
  withTranscoder ? true,
  withVoicemail ? true,
}:
let
  pins = lib.importJSON ./sources.json;
  sources = lib.mapAttrs (
    name: source:
    if source ? project then
      fetchFromGitLab {
        domain = "gitlab.linphone.org";
        group = lib.head (lib.splitString "/" source.project);
        owner = lib.concatStringsSep "/" (lib.init (lib.tail (lib.splitString "/" source.project)));
        repo = baseNameOf source.project;
        inherit (source) rev hash;
      }
    else
      fetchFromGitHub {
        owner = "Mbed-TLS";
        repo = name;
        inherit (source) rev hash;
      }
  ) pins.sources;

  # liblinphone brings mediastreamer2, and the codecs with it.
  withLinphone = withB2bua || withRegevent || withVoicemail;
  withMediastreamer = withLinphone || withTranscoder;

  # The access tokens for Firebase come from a Python script.
  python = python3.withPackages (ps: [
    ps.google-auth
    ps.requests
  ]);
in
stdenv.mkDerivation {
  pname = "flexisip";
  inherit (pins) version;

  src = sources.flexisip;

  # The archives of the sources have empty folders where submodules belong.
  postUnpack =
    let
      submodules = {
        "submodules/externals/sofia-sip" = sources.sofia-sip;
        "submodules/externals/xsd" = sources.xsd;
        "linphone-sdk" = sources.linphone-sdk;
        "linphone-sdk/external/decaf" = sources.decaf;
        "linphone-sdk/external/mbedtls" = sources.mbedtls;
        "linphone-sdk/external/mbedtls/framework" = sources.mbedtls-framework;
        "linphone-sdk/external/soci" = sources.soci;
        "linphone-sdk/external/srtp" = sources.srtp;
      };
    in
    lib.concatMapStrings (path: ''
      rmdir "$sourceRoot/${path}"
      cp -r --no-preserve=mode ${submodules.${path}} "$sourceRoot/${path}"
    '') (lib.sort (a: b: lib.stringLength a < lib.stringLength b) (lib.attrNames submodules));

  strictDeps = true;

  nativeBuildInputs = [
    cmake
    doxygen
    ninja
    perl
    pkg-config
    (python3.withPackages (ps: [
      ps.pystache
      ps.six
    ]))
    yasm
  ]
  ++ lib.optional withSnmp net-snmp; # net-snmp-config

  buildInputs = [
    boost
    hiredis
    libmysqlclient
    nghttp2
    openssl
    python
    sqlite
    systemdLibs
    zlib
  ]
  ++ lib.optionals withMediastreamer [
    gsm
    libopus
    libvpx
    speex
    speexdsp
  ]
  ++ lib.optionals (withLinphone || withPresence) [
    jsoncpp
    libxml2
    xercesc
  ]
  ++ lib.optionals withOpenIdConnect [
    cpp-jwt
    nlohmann_json
  ]
  ++ lib.optional withPostgresql libpq
  ++ lib.optional withSnmp net-snmp;

  cmakeFlags = [
    (lib.cmakeFeature "FLEXISIP_VERSION" pins.version)
    (lib.cmakeFeature "LINPHONESDK_VERSION" pins.sdkVersion)
    # Flexisip puts the prefix before it to find its plugins.
    (lib.cmakeFeature "CMAKE_INSTALL_LIBDIR" "lib")
    (lib.cmakeFeature "CMAKE_INSTALL_LOCALSTATEDIR" "/var")
    (lib.cmakeFeature "SYSCONF_INSTALL_DIR" "${placeholder "out"}/etc")
    (lib.cmakeFeature "FLEXISIP_SYSTEMD_INSTALL_DIR" "${placeholder "out"}/lib/systemd/system")
    (lib.cmakeBool "ENABLE_STRICT" false)
    (lib.cmakeBool "ENABLE_B2BUA" withB2bua)
    (lib.cmakeBool "ENABLE_EXTERNAL_AUTH_PLUGIN" withExternalAuth)
    (lib.cmakeBool "ENABLE_OPENID_CONNECT" withOpenIdConnect)
    (lib.cmakeBool "ENABLE_PRESENCE" withPresence)
    (lib.cmakeBool "ENABLE_REGEVENT" withRegevent)
    (lib.cmakeBool "ENABLE_SNMP" withSnmp)
    (lib.cmakeBool "ENABLE_SOCI_POSTGRESQL_BACKEND" withPostgresql)
    (lib.cmakeBool "ENABLE_TRANSCODER" withTranscoder)
    (lib.cmakeBool "ENABLE_VOICEMAIL" withVoicemail)
  ];

  # It isn't in a folder where programs look by default.
  env.NIX_LDFLAGS = "-rpath ${lib.getLib libmysqlclient}/lib/mariadb";

  doInstallCheck = true;
  nativeInstallCheckInputs = [ versionCheckHook ];

  # What `flexisip --server` can run.
  passthru.servers = [
    "proxy"
  ]
  ++ lib.optional withPresence "presence"
  ++ lib.optional withRegevent "regevent"
  ++ lib.optional withB2bua "b2bua"
  ++ lib.optional withVoicemail "voicemail";

  meta = {
    description = "SIP proxy with push notifications, presence, back-to-back calls and voicemail";
    homepage = "https://www.linphone.org/en/flexisip-sip-server/";
    changelog = "https://gitlab.linphone.org/BC/public/flexisip/-/blob/${pins.version}/CHANGELOG.md";
    license = lib.licenses.agpl3Plus;
    mainProgram = "flexisip";
    platforms = lib.platforms.linux;
  };
}
