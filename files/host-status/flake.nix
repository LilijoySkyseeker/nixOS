# Runs the tools from this host and each generation. No downloads.
{
  outputs = { self }: {
    apps.x86_64-linux.job = {
      type = "app";
      program = "${self}/status.sh";
    };
  };
}
