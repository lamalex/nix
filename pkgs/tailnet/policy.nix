let
  owner = "lamalex@github";
  executor = "tag:spindle-executor";
  # Live USB systems, joined with `join-tailnet`. They reach nothing.
  installer = "tag:installer";
  tags = [ "tag:ci-runner" "tag:ecs-runner" "tag:github-actions-ci" "tag:retired" installer ];
  # Add "rex-tellar" "rex-tellar-v6" here and to destinations once Tellar's
  # Rex has enrolled. Planning fails for a destination that doesn't exist.
  rex = [ "rex-pakled" "rex-pakled-v6" "rubicuniii-rex" "rubicuniii-rex-v6" ];
  tcp = [ "pakled:22" "pakled-v6:22" "pakled:443" "pakled:53" ]
    ++ map (host: "${host}:443") rex;
  udp = [ "pakled:53" ];
in
{
  tailnet = "lamalex.github";
  inherit owner;
  destinations = [ "pakled" "rex-pakled" "rubicuniii-rex" ];
  # jj also covers index, knot and plc. Leave the public parent zone alone.
  splitDns = {
    resolver = "pakled";
    suffixes = [ "jj.launi.me" "id.launi.me" "_atproto.alex.launi.me" ];
  };
  # SHA-256 of nodeId, so a rename cannot bypass the cutover check and
  # the public flake need not contain the old machines' names or IDs.
  retired = [
    "cd09c5768aceff9143430cc482d6acf0c79f62ce671d1e95f22ff4e8dd31db12"
    "256988ac7c27f3aa5db455d0d9dfd7cfb61f8c65d2ba21b35d5dd49b4e898cdd"
    "f27df88aa3059df2d2823b6483f85b6f5ba2696ad1c9b5249b4ed8383f0ed269"
  ];

  # Resolve host aliases at plan time. Only the existing SSH and Rex
  # endpoints use IPv6; the pilot gateway binds to Pakled's IPv4 only.
  policy = {
    tagOwners = builtins.listToAttrs (map (name: { inherit name; value = [ "autogroup:admin" ]; }) (tags ++ [ executor ]));
    ssh = [ {
      action = "check";
      src = [ "autogroup:member" ];
      dst = [ "autogroup:self" ];
      users = [ "autogroup:nonroot" "root" ];
    } ];
    grants = [
      { src = [ owner ]; dst = [ "pakled" "pakled-v6" ]; ip = [ "tcp:22" ]; }
      { src = [ owner ]; dst = [ "pakled" ]; ip = [ "tcp:443" "tcp:53" "udp:53" ]; }
      { src = [ owner ]; dst = rex; ip = [ "tcp:443" ]; }
      # Tellar: the mill, Knot checkouts and split DNS on Pakled, nothing else.
      { src = [ executor ]; dst = [ "pakled" ]; ip = [ "tcp:443" "tcp:53" "udp:53" ]; }
      { src = [ owner ]; dst = [ executor ]; ip = [ "tcp:22" ]; }
      # SSH and Rex (Tailscale Serve on 7297) on live installers.
      { src = [ owner ]; dst = [ installer ]; ip = [ "tcp:22" "tcp:7297" ]; }
    ];
    tests = [
      { src = owner; proto = "tcp"; accept = tcp; deny = [ "pakled:8080" "pakled-v6:443" ]; }
      { src = owner; proto = "udp"; accept = udp; deny = [ "pakled:443" ]; }
      { src = executor; proto = "tcp"; accept = [ "pakled:443" "pakled:53" ]; deny = [ "pakled:22" "pakled-v6:22" "pakled:8080" ] ++ map (host: "${host}:443") rex; }
      { src = executor; proto = "udp"; accept = udp; }
    ] ++ builtins.concatMap (src: [
      { inherit src; proto = "tcp"; deny = tcp; }
      { inherit src; proto = "udp"; deny = udp; }
    ]) tags;
  };
}
