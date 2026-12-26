# =============================================================================
# Voltline, a browser game: contract v10
#
# The whole game is one HTML file that runs in the player's browser. Nothing
# of it runs here, so there's no container, no unit, no port of its own and no
# secret. nginx hands out the file, and that's all.
#
#   internet -> router 443 -> nginx (modules/remote-access.nix) -> one file
#
# It has its own name and its own certificate:
#
#   - Its own name, so the browser keeps it apart from Jellyfin. Pages under
#     one name share storage, and Jellyfin keeps its sign-in there.
#   - Its own certificate, so a failed renewal here can't take down the one
#     the Roku needs.
#
# DuckDNS answers for every name below ours without being told about it, and
# the ACME client writes its proof to the parent name. The token and the
# updater in remote-access.nix cover both.
#
# The file isn't in this repo or in the Nix store. The voltline repo's
# tools/deploy.sh copies it in, so a new version needs no rebuild here.
# =============================================================================
{ ... }:

let
  name = "voltline.vvovv.duckdns.org";
  dir = "/srv/voltline";
in
{
  # frank is in the media group, which is what lets the deploy script write.
  systemd.tmpfiles.rules = [
    "d ${dir} 0775 media media -"
  ];

  security.acme.certs.${name} = {
    dnsProvider = "duckdns";
    environmentFile = "/var/lib/secrets/duckdns.env";
    group = "nginx";
  };

  # DuckDNS holds one proof at a time for all the names below ours, so two
  # renewals at once would overwrite each other.
  security.acme.maxConcurrentRenewals = 1;

  services.nginx.virtualHosts.${name} = {
    # Not forceSSL. That would also listen on port 80, which stays closed.
    onlySSL = true;
    useACMEHost = name;
    root = dir;

    # One page and nothing else. The older versions the deploy script keeps
    # beside it are never served.
    locations."= /" = {
      tryFiles = "/index.html =404";
      extraConfig = ''
        limit_except GET { deny all; }

        # Ask every time whether there's a newer version. If not, the answer
        # is a few bytes.
        add_header Cache-Control "no-cache" always;

        # The page may run its own code and reach nothing else, not even this
        # server.
        add_header Content-Security-Policy "default-src 'none'; script-src 'unsafe-inline' blob: data:; worker-src blob: data:; style-src 'unsafe-inline'; img-src data: blob:; font-src data: blob:; media-src data: blob:; connect-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'" always;
        add_header X-Content-Type-Options "nosniff" always;
        add_header Referrer-Policy "no-referrer" always;
        add_header X-Robots-Tag "noindex" always;
        add_header Strict-Transport-Security "max-age=31536000" always;

        gzip on;
        gzip_comp_level 6;
      '';
    };
    locations."/".return = "404";
  };
}
