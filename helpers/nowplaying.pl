# Charge le pont MediaRemote (voir NowPlayingBridge.m) et lance sa boucle.
use strict;
use DynaLoader;
$| = 1;
my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
my $sym = DynaLoader::dl_find_symbol($lib, "di_nowplaying_run") or die "symbole introuvable";
my $run = DynaLoader::dl_install_xsub("main::di_nowplaying_run", $sym);
&$run();
