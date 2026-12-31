use strict;
use warnings;

use Time::HiRes ();

require Irssi::TextUI;
require Irssi;

# Enable for debugging purposes only.
# use Data::Dumper;

our $VERSION = '2.00';
our %IRSSI = (
    name        => 'is-pd-bot',
    description => 'Colours from Mattermost is-pd-bot and things',
    authors     => 'Haw Loeung',
    contact     => 'hloeung/Freenode',
    license     => 'GPL',
);

my $pd_url;

Irssi::settings_add_str('matterircd_complete', 'matterircd_complete_networks', '');
Irssi::settings_add_str('is_pd_bot', 'is_pd_bot_nick', 'is-pd-bot');
Irssi::settings_add_str('is_pd_bot', 'is_pd_bot_pagerduty_channel', 'is-pagerduty');
Irssi::settings_add_str('is_pd_bot', 'is_pd_bot_pagerduty_url', 'https://canonical.pagerduty.com/incidents/');
Irssi::settings_add_int('is_pd_bot', 'is_pd_bot_pagerduty_cache_size', 20);
Irssi::settings_add_int('is_pd_bot', 'pagerduty_cache_size', -1);
Irssi::settings_add_bool('is_pd_bot', 'is_pd_bot_rejoin_urls', 1);
Irssi::settings_add_int('is_pd_bot', 'is_pd_bot_rejoin_timeout', 500);
Irssi::settings_add_bool('is_pd_bot', 'is_pd_bot_compact_format', 0);
Irssi::settings_add_int('is_pd_bot', 'is_pd_bot_compact_timeout', 500);


# Cached settings & derived values
my $CHATNETS_RAW;
my %CHATNETS;
my $PD_CHANNEL;
my $PD_CHANNEL_LC;
my $BOT_NICK;
my $BOT_NICK_LC;
my $BOT_NICK_PREFIX;
my $BOT_MESSAGES_NICK_LC;
my $PD_CACHE_SIZE;
my $SHORT_THREAD_LEN;
my $REJOIN_URLS;
my $REJOIN_TIMEOUT;
my $COMPACT_FORMAT;
my $COMPACT_TIMEOUT;
my $BOT_QUOTE_RE1;
my $BOT_QUOTE_RE2;

sub get_pagerduty_cache_size {
    if (!defined $PD_CACHE_SIZE) {
        my $legacy = Irssi::settings_get_int('pagerduty_cache_size');
        if (defined($legacy) && $legacy > 0) {
            $PD_CACHE_SIZE = $legacy;
        } else {
            my $new = Irssi::settings_get_int('is_pd_bot_pagerduty_cache_size');
            $PD_CACHE_SIZE = (defined($new) && $new > 0) ? $new : 20;
        }
    }
    return $PD_CACHE_SIZE;
}

# Migrate legacy setting if customized
my $legacy_cache_size = Irssi::settings_get_int('pagerduty_cache_size');
if ($legacy_cache_size > 0) {
    if (Irssi::settings_get_int('is_pd_bot_pagerduty_cache_size') == 20) {
        Irssi::settings_set_int('is_pd_bot_pagerduty_cache_size', $legacy_cache_size);
    }
    Irssi::settings_set_int('pagerduty_cache_size', -1);
}

sub _ensure_bot_nick {
    if (!defined $BOT_NICK) {
        $BOT_NICK        = Irssi::settings_get_str('is_pd_bot_nick');
        $BOT_NICK        = 'is-pd-bot' unless defined($BOT_NICK) && length($BOT_NICK);
        $BOT_NICK_LC     = lc($BOT_NICK);
        $BOT_NICK_PREFIX = "$BOT_NICK_LC/";
    }
}

sub get_pagerduty_url {
    if (!defined $pd_url) {
        $pd_url = Irssi::settings_get_str('is_pd_bot_pagerduty_url');
        $pd_url = 'https://canonical.pagerduty.com/incidents/' unless defined($pd_url) && length($pd_url);
        $pd_url =~ s{/+$}{};
        $pd_url .= '/';
    }
    return $pd_url;
}

sub get_pagerduty_channel {
    if (!defined $PD_CHANNEL) {
        $PD_CHANNEL = Irssi::settings_get_str('is_pd_bot_pagerduty_channel');
        $PD_CHANNEL = 'is-pagerduty' unless defined($PD_CHANNEL) && length($PD_CHANNEL);
        $PD_CHANNEL = "#$PD_CHANNEL" unless $PD_CHANNEL =~ /^#/;
        $PD_CHANNEL_LC = lc($PD_CHANNEL);
    }
    return $PD_CHANNEL;
}

sub _ensure_bot_quote_res {
    if (!defined $BOT_QUOTE_RE1) {
        _ensure_bot_nick();
        my $pd_chan   = get_pagerduty_channel();
        my $bot_quote = qr/\Q${BOT_NICK}\E(?:\/\Q${pd_chan}\E)?/;
        $BOT_QUOTE_RE1 = qr/\(re (?>[^()]|(?<paren>\((?>[^()]|(?&paren))*\)))*?\@$bot_quote: (?>[^()]|(?&paren))*\)/;
        $BOT_QUOTE_RE2 = qr/\(re [^)]*?\@$bot_quote: .*?\)/;
    }
}

sub get_rejoin_urls {
    return $REJOIN_URLS //= (Irssi::settings_get_bool('is_pd_bot_rejoin_urls') ? 1 : 0);
}

sub get_rejoin_timeout {
    if (!defined $REJOIN_TIMEOUT) {
        my $ms = Irssi::settings_get_int('is_pd_bot_rejoin_timeout');
        $REJOIN_TIMEOUT = ($ms && $ms > 0) ? ($ms < 10 ? 10 : $ms) : 500;
    }
    return $REJOIN_TIMEOUT;
}

sub get_compact_format {
    return $COMPACT_FORMAT //= (Irssi::settings_get_bool('is_pd_bot_compact_format') ? 1 : 0);
}

sub get_compact_timeout {
    if (!defined $COMPACT_TIMEOUT) {
        my $ms = Irssi::settings_get_int('is_pd_bot_compact_timeout');
        $COMPACT_TIMEOUT = ($ms && $ms > 0) ? ($ms < 10 ? 10 : $ms) : 500;
    }
    return $COMPACT_TIMEOUT;
}

sub chatnet_enabled {
    my ($server_or_chatnet) = @_;
    return 0 unless defined $server_or_chatnet;

    if (!defined($CHATNETS_RAW)) {
        $CHATNETS_RAW = Irssi::settings_get_str('matterircd_complete_networks');
        %CHATNETS = map { lc($_) => 1 } split(/\s+/, $CHATNETS_RAW);
    }
    return 1 if exists $CHATNETS{'*'};

    if (ref($server_or_chatnet)) {
        return 1 if defined $server_or_chatnet->{chatnet} && exists $CHATNETS{lc($server_or_chatnet->{chatnet})};
        return 1 if defined $server_or_chatnet->{tag}     && exists $CHATNETS{lc($server_or_chatnet->{tag})};
        return 0;
    }
    return exists $CHATNETS{lc($server_or_chatnet)};
}

sub _reset_settings_cache {
    $CHATNETS_RAW = $PD_CHANNEL = $PD_CHANNEL_LC = $BOT_NICK = $BOT_NICK_LC
        = $BOT_NICK_PREFIX = $BOT_MESSAGES_NICK_LC = $pd_url
        = $PD_CACHE_SIZE = $SHORT_THREAD_LEN
        = $REJOIN_URLS = $REJOIN_TIMEOUT
        = $COMPACT_FORMAT = $COMPACT_TIMEOUT
        = $BOT_QUOTE_RE1 = $BOT_QUOTE_RE2 = undef;
}
Irssi::signal_add('setup changed', '_reset_settings_cache');
Irssi::signal_add('setup reread',  '_reset_settings_cache');

sub _wi_print {
    my ($wi, $msg) = @_;
    if ($wi) {
        $wi->print($msg);
    } else {
        Irssi::print($msg);
    }
}

my @FALLBACK_THREAD_COLORS = qw(03 04 06 07 09 10 11 12 13);

sub resolve_thread_id {
    my ($target, $id) = @_;
    return $id unless defined $id && length $id;
    $id =~ s/(?:…|\.\.\.)\z//;
    return $id if is_canonical_tid($id);
    my $resolver = defined &Irssi::Script::matterircd_complete::msgthreadid_find
        ? \&Irssi::Script::matterircd_complete::msgthreadid_find
        : defined &Irssi::Script::Matterircd_Tab_Auto_Complete::msgthreadid_find
            ? \&Irssi::Script::Matterircd_Tab_Auto_Complete::msgthreadid_find : undef;
    if ($resolver) {
        local $@;
        my $full = eval { $resolver->($target, $id) };
        Irssi::print("is-pd-bot: thread ID lookup failed: $@") if $@;
        return $full if defined $full && length $full;
    }
    return $id;
}

sub thread_color {
    my ($id) = @_;
    return "\x03" . '03' unless defined $id && length $id;
    my $colorer = defined &Irssi::Script::matterircd_complete::thread_color
        ? \&Irssi::Script::matterircd_complete::thread_color
        : defined &Irssi::Script::Matterircd_Tab_Auto_Complete::thread_color
            ? \&Irssi::Script::Matterircd_Tab_Auto_Complete::thread_color : undef;
    if ($colorer) {
        local $@;
        my $color = eval { $colorer->($id) };
        Irssi::print("is-pd-bot: thread color lookup failed: $@") if $@;
        return $color if defined $color && length $color;
    }
    # Fallback deterministic mIRC color if matterircd_complete is unavailable
    my $lc_id = lc($id);
    my $n = 0;
    my $num_colors = scalar(@FALLBACK_THREAD_COLORS);
    for (my $i = 0; $i < length($lc_id); $i++) {
        $n = ($n * 31 + ord(substr($lc_id, $i, 1))) % $num_colors;
    }
    return "\x03" . $FALLBACK_THREAD_COLORS[$n];
}

sub get_short_thread_len {
    if (!defined $SHORT_THREAD_LEN) {
        my $len = Irssi::settings_get_int('matterircd_complete_message_thread_id_min')
            || Irssi::settings_get_int('matterircd_complete_shorten_message_thread_id');
        $SHORT_THREAD_LEN = ($len && $len > 0) ? $len : 5;
    }
    return $SHORT_THREAD_LEN;
}

sub short_thread_id {
    my ($id, $len) = @_;
    return $id unless defined $id && length $id;
    $len //= get_short_thread_len();
    my $id_len = length($id);
    my $thread_m_style = ($id_len == 3 && $id =~ /\A[0-9a-f]{3}\z/) ? 1 : 0;
    if (($len < 25) && ($thread_m_style != 1) && ($id_len > $len)) {
        return substr($id, 0, $len) . '…';
    }
    return $id;
}

my %PD_CACHE;
my %PENDING_PD_ID;
my %PENDING_TID;
my %PENDING_SINCE;
my %THREAD_PD_MAP;
my %THREAD_PD_ORDER;
my %PD_STATUS;

sub _in_array {
    my ($arr, $val) = @_;
    return 0 unless $arr;
    for my $item (@$arr) {
        return 1 if $item eq $val;
    }
    return 0;
}

sub is_canonical_tid {
    my ($tid) = @_;
    return 0 unless defined $tid;
    my $len = length($tid);
    return ($len == 26 && $tid =~ /\A[0-9a-z]{26}\z/)
        || ($len == 44 && $tid =~ /\A\$[0-9A-Za-z\-_\.]{43}\z/) ? 1 : 0;
}

sub is_pd_id_mapped {
    my ($server_tag, $id) = @_;
    return 0 unless defined $id && exists $THREAD_PD_MAP{$server_tag};
    for my $mapped_id (values %{$THREAD_PD_MAP{$server_tag}}) {
        return 1 if $mapped_id eq $id;
    }
    return 0;
}

sub pd_cache_matches_filter {
    my ($server_tag, $pd_id, $filter) = @_;
    return 1 unless defined($filter) && length($filter);
    my $filter_lc = lc($filter);
    return 1 if index(lc($pd_id), $filter_lc) >= 0;
    my $status = (exists $PD_STATUS{$server_tag}) ? ($PD_STATUS{$server_tag}{$pd_id} // '') : '';
    return index(lc($status), $filter_lc) >= 0;
}

sub is_thread_alias {
    my ($server_tag, $tid1, $tid2) = @_;
    return 1 if $tid1 eq $tid2;

    if (index($tid1, $tid2) == 0 || index($tid2, $tid1) == 0) {
        my $short = (length($tid1) < length($tid2)) ? $tid1 : $tid2;

        if ($server_tag && (my $map = $THREAD_PD_MAP{$server_tag})) {
            my $seen_pd;
            for my $k (keys %$map) {
                next unless index($k, $short) == 0 || index($short, $k) == 0;
                my $v = $map->{$k};
                return 0 if defined $seen_pd && $seen_pd ne $v;
                $seen_pd = $v;
            }
        }
        return 1;
    }
    return 0;
}

sub find_thread_pd_id {
    my ($server_tag, $target_tid) = @_;
    return undef unless $server_tag && defined($target_tid) && length($target_tid);
    my $map = $THREAD_PD_MAP{$server_tag} or return undef;

    # Exact match on stored key (full/canonical or existing)
    if (exists $map->{$target_tid}) {
        return $map->{$target_tid};
    }

    # If target_tid is already canonical, do not prefix-match other threads
    return undef if is_canonical_tid($target_tid);

    # Unresolved short ID fallback: prefix match against stored full keys
    my $found_pd;
    for my $k (keys %$map) {
        next unless index($k, $target_tid) == 0;
        my $v = $map->{$k};
        return undef if defined $found_pd && $found_pd ne $v;
        $found_pd = $v;
    }
    return $found_pd;
}

sub set_thread_pd_map {
    my ($server_tag, $tid, $pd_id) = @_;
    return unless $server_tag && $tid && $pd_id;
    my $map   = ($THREAD_PD_MAP{$server_tag}   //= {});
    my $order = ($THREAD_PD_ORDER{$server_tag} //= []);
    my $prev_pd_id = $map->{$tid};

    # Fast path: mapping unchanged and already most-recently-used
    if (defined $prev_pd_id && $prev_pd_id eq $pd_id && @$order && $order->[-1] eq $tid) {
        return;
    }

    # If tid is canonical, upgrade any unexpanded shorter prefix stored for this incident
    if (is_canonical_tid($tid)) {
        for my $k (keys %$map) {
            if ($k ne $tid && index($tid, $k) == 0 && $map->{$k} eq $pd_id) {
                delete $map->{$k};
            }
        }
    }

    $map->{$tid} = $pd_id;
    # Maintain LRU ordering (single pass also prunes any upgraded prefix keys)
    @$order = grep { $_ ne $tid && exists $map->{$_} } @$order;
    push(@$order, $tid);
    if (@$order > 50) {
        my $old_tid   = shift(@$order);
        my $old_pd_id = delete $map->{$old_tid};
        if ($old_pd_id && !_in_array($PD_CACHE{$server_tag}, $old_pd_id) && !is_pd_id_mapped($server_tag, $old_pd_id)) {
            delete $PD_STATUS{$server_tag}{$old_pd_id};
        }
    }
    if ($prev_pd_id && $prev_pd_id ne $pd_id && !_in_array($PD_CACHE{$server_tag}, $prev_pd_id) && !is_pd_id_mapped($server_tag, $prev_pd_id)) {
        delete $PD_STATUS{$server_tag}{$prev_pd_id};
    }
}

sub cmd_pagerduty_cache_dump {
    my ($data, $server, $wi) = @_;

    return unless chatnet_enabled($server);
    my $server_tag = $server ? $server->{tag} : '';
    my @threads = grep { exists $THREAD_PD_MAP{$server_tag}{$_} } @{$THREAD_PD_ORDER{$server_tag} // []};
    my ($limit) = $data =~ /(?:^|\s)(\d+)(?:\s|$)/;
    my $filter = $data;
    $filter =~ s/(?:^|\s)\Q$limit\E(?=\s|$)// if defined $limit;
    $filter =~ s/^\s+|\s+$//g;
    @threads = grep {
        pd_cache_matches_filter($server_tag, $THREAD_PD_MAP{$server_tag}{$_}, $filter)
    } @threads;

    if ($server_tag && @threads) {
        if ($limit && $limit > 0 && @threads > $limit) {
            splice(@threads, 0, @threads - $limit);
        }

        _wi_print($wi, 'Mapped Threads:');
        foreach my $t (@threads) {
            my $col = thread_color($t);
            my $short_t = short_thread_id($t);
            my $pd_id = $THREAD_PD_MAP{$server_tag}{$t};
            my $status_str = (exists $PD_STATUS{$server_tag}{$pd_id} && length $PD_STATUS{$server_tag}{$pd_id}) ? " ($PD_STATUS{$server_tag}{$pd_id})" : "";
            _wi_print($wi, "${col}[${short_t}]\x0f ➜ $pd_id$status_str");
        }
    } else {
        _wi_print($wi, 'No mapped PagerDuty incidents matching filter, see ' . get_pagerduty_url());
    }
};
Irssi::command_bind('pagerduty_cache_dump', 'cmd_pagerduty_cache_dump');

sub cmd_pagerduty_cache_dump_active {
    my ($data, $server, $wi) = @_;

    return unless chatnet_enabled($server);
    my $server_tag = $server ? $server->{tag} : '';

    my $cache = $PD_CACHE{$server_tag} // [];
    if (scalar(@$cache) == 0) {
        _wi_print($wi, 'Empty active PagerDuty incidents in cache, see ' . get_pagerduty_url());
    } else {
        my @items = @$cache;
        my ($limit) = $data =~ /(?:^|\s)(\d+)(?:\s|$)/;
        my $filter = $data;
        $filter =~ s/(?:^|\s)\Q$limit\E(?=\s|$)// if defined $limit;
        $filter =~ s/^\s+|\s+$//g;
        @items = grep { pd_cache_matches_filter($server_tag, $_, $filter) } @items;
        if ($limit && $limit > 0 && @items > $limit) {
            splice(@items, $limit);
        }
        @items = reverse @items;

        if (!@items) {
            _wi_print($wi, 'No active PagerDuty incidents matching filter.');
            return;
        }

        my $short_len = get_short_thread_len();
        my $unmapped_prefix = '—' . (' ' x ($short_len + 5));
        my $base_url = get_pagerduty_url();

        my %pd_to_tid;
        if ($server_tag && (my $map = $THREAD_PD_MAP{$server_tag})) {
            for my $t (@{$THREAD_PD_ORDER{$server_tag} // []}) {
                my $mapped_pd = $map->{$t};
                $pd_to_tid{$mapped_pd} = $t if defined $mapped_pd;
            }
        }

        _wi_print($wi, 'Active PagerDuty incidents:');
        foreach my $pd_id (@items) {
            my $status_str = ' ' x 20;
            if (exists $PD_STATUS{$server_tag}{$pd_id} && length $PD_STATUS{$server_tag}{$pd_id}) {
                my $st = $PD_STATUS{$server_tag}{$pd_id};
                my ($word) = $st =~ /([A-Z]+)$/;
                my $pad = ' ' x (14 - length($word // ''));
                $status_str = " ($st)$pad";
            }
            my $thread_prefix = $unmapped_prefix;
            if (defined(my $t = $pd_to_tid{$pd_id})) {
                my $col = thread_color($t);
                my $short_t = short_thread_id($t, $short_len);
                my $pad = ($short_len + 1) - length($short_t);
                my $pad_str = ' ' x ($pad > 0 ? $pad : 0);
                $thread_prefix = "${col}[${short_t}]\x0f$pad_str ➜ ";
            }
            _wi_print($wi, "${thread_prefix}$pd_id$status_str ➜ ${base_url}$pd_id");
        }
    }
};
Irssi::command_bind('pagerduty_cache_dump_active', 'cmd_pagerduty_cache_dump_active');

my %PD_CACHE_INDEX;

sub cmd_pagerduty_cache_clear {
    my ($data, $server, $wi) = @_;

    return unless chatnet_enabled($server);
    my $server_tag = $server ? $server->{tag} : '';
    my $filter = $data // '';
    $filter =~ s/^\s+|\s+$//g;
    my $clear_all = !length($filter) || lc($filter) eq 'all';
    my %pd_ids = map { $_ => 1 } (
        @{$PD_CACHE{$server_tag} // []},
        values %{$THREAD_PD_MAP{$server_tag} // {}},
        keys %{$PD_STATUS{$server_tag} // {}},
        (defined($PENDING_PD_ID{$server_tag}) ? $PENDING_PD_ID{$server_tag} : ())
    );
    my @removed = grep {
        $clear_all || index(lc($_), lc($filter)) >= 0
            || index(lc($PD_STATUS{$server_tag}{$_} // ''), lc($filter)) >= 0
    } keys %pd_ids;

    my %removed = map { $_ => 1 } @removed;

    my $pending_tid_pd_id = defined($PENDING_TID{$server_tag})
        ? find_thread_pd_id($server_tag, $PENDING_TID{$server_tag}) : undef;
    if ($clear_all
        || (defined($PENDING_PD_ID{$server_tag}) && exists $removed{$PENDING_PD_ID{$server_tag}})
        || (defined($pending_tid_pd_id) && exists $removed{$pending_tid_pd_id})) {
        delete $PENDING_PD_ID{$server_tag};
        delete $PENDING_TID{$server_tag};
        delete $PENDING_SINCE{$server_tag};
    }

    if (@removed) {
        if (my $cache = $PD_CACHE{$server_tag}) {
            @$cache = grep { !exists $removed{$_} } @$cache;
        }
        if (my $map = $THREAD_PD_MAP{$server_tag}) {
            for my $tid (keys %$map) {
                delete $map->{$tid} if exists $removed{$map->{$tid}};
            }
        }
        if (my $statuses = $PD_STATUS{$server_tag}) {
            delete @$statuses{@removed};
        }
    }
    if (my $order = $THREAD_PD_ORDER{$server_tag}) {
        my $map = $THREAD_PD_MAP{$server_tag} // {};
        @$order = grep { exists $map->{$_} } @$order;
    }
    $PD_CACHE_INDEX{$server_tag} = 0;

    _wi_print($wi, @removed ? 'Cleared ' . scalar(@removed) . ' PagerDuty incident(s).' : 'No cached PagerDuty incidents matched.');
};
# Using _purge instead of _clear to avoid accidentally clearing on first tab-completion.
Irssi::command_bind('pagerduty_cache_purge', 'cmd_pagerduty_cache_clear');

my %REJOIN_BUFFER;
our $REJOINING = 0;

my %COMPACT_BUFFER;
our $COMPACT_EMITTING = 0;

# Keep alternation flat so Perl compiles a fast TRIE instead of backtracking
my $SPACE_RE = qr/(?:\xc2\xa0|\x{a0}|\xe2\x80[\x80-\x8b]|\xe2\x80\xaf|\xe2\x81\x9f|\xe2\xa0\x80|\xe3\x80\x80|\xe3\x85\xa4)/;

sub _strip_irc_fmt {
    my ($s) = @_;
    return '' unless defined $s;
    $s =~ s/\x03(?:\d{1,2}(?:,\d{1,2})?)?//g if index($s, "\x03") >= 0;
    $s =~ s/\x04(?:[0-9a-fA-F]{6}(?:,[0-9a-fA-F]{6})?)?//g if index($s, "\x04") >= 0;
    $s =~ tr/\x02\x0f\x11\x16\x1d\x1e\x1f//d;
    return $s;
}

# Normalizes multi-byte Unicode spaces (NBSP, Braille blank, Hangul filler, etc.)
sub _clean_text {
    my ($s) = @_;
    return '' unless defined $s;
    $s =~ s/$SPACE_RE/ /g;
    return _strip_irc_fmt($s);
}

my $FMT_BYTE       = qr/(?:[\x02\x0f\x11\x16\x1d\x1e\x1f]|\x03(?:\d{1,2}(?:,\d{1,2})?)?|\x04(?:[0-9a-fA-F]{6}(?:,[0-9a-fA-F]{6})?)?)/;
my $FMT_RE         = qr/$FMT_BYTE*/;
my $TS_PAT         = qr/(?:\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}(?::\d{2})?\]|\[\d{1,2}:\d{2}(?::\d{2})?\]|\d{1,2}:\d{2}(?::\d{2})?>)/;
my $TID_TOKEN      = qr/(?:(?:->|↪)?\@\@(?:[0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.)?|(?:->|↪)(?:[0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.)?|(?:[0-9a-f]{3}|[0-9a-z]{26}|\$[0-9A-Za-z\-_\.]{43}|[0-9a-z]{1,25}(?:…|\.\.\.)))/;
my $TAG_PAT        = qr/\[$FMT_RE$TID_TOKEN$FMT_RE(?:,(?:$FMT_BYTE|\s)*$TID_TOKEN$FMT_RE)*\]/;
my $CLEAN_TAG_PAT  = qr/\[$TID_TOKEN(?:,\s*$TID_TOKEN)*\]/;
my $BLOCK_PREFIX   = qr/^\s*(?:$FMT_RE$TS_PAT$FMT_RE\s+)?(?:$FMT_RE$TAG_PAT$FMT_RE\s+)?$FMT_RE\s*(?:🮇|\|)/;
my $CLEAN_BLOCK_PREFIX = qr/^\s*(?:$TS_PAT\s+)?(?:$CLEAN_TAG_PAT\s+)?(?:🮇|\|)/;

# Precompiled composite prefix/stripping patterns (avoids runtime regex recompilation)
my $LEAD_TS_RE          = qr/^\s*$TS_PAT\s*/;
my $LEAD_TS_FMT_RE      = qr/^\s*($FMT_RE$TS_PAT$FMT_RE)\s*/;
my $LEAD_TAG_FMT_RE     = qr/^\s*($FMT_RE$TAG_PAT$FMT_RE)\s*/;
my $LEAD_BAR_CAPTURE_RE = qr/^\s*($FMT_RE\s*(?:🮇|\|)\s*(?:\x0f|\x03)?)/;
my $STRIP_TS_FMT_RE     = qr/^\s*$FMT_RE$TS_PAT$FMT_RE\s*/;
my $STRIP_TAG_FMT_RE    = qr/^$FMT_RE$TAG_PAT$FMT_RE\s*/;
my $STRIP_BAR_FMT_RE    = qr/^$FMT_RE(?:🮇|\|)$FMT_RE\s*/;

# Distinguishes genuine bot post boundaries from bracketed/bullet prose continuations
my $INCOMPLETE_TAG      = qr/\[(?:(?:->|↪)(?:\@\@)?|\@\@)[^\]]*/;
my $LOG_ALERT_HEADER    = qr/\[(?:FIRING|RESOLVED|WARNING|ERROR|INFO|DEBUG|CRITICAL|ALERT|OK|CRIT|WARN)(?::|\s|\])/i;
my $NEW_MSG_BOUNDARY    = qr/^\s*(?:$CLEAN_TAG_PAT|$INCOMPLETE_TAG|$LOG_ALERT_HEADER|🮇|\||➥\s)/;
my $INCOMPLETE_TAG_LINE_RE = qr/^\s*(?:$TS_PAT\s+)?\[(?:(?:->|↪)(?:\@\@)?|\@\@)[^\]]*\z/;
my $INCOMPLETE_TAG_FMT_RE  = qr/^\s*(?:$FMT_RE$TS_PAT$FMT_RE\s+)?$FMT_RE\[$FMT_RE(?:(?:->|↪)(?:\@\@)?|\@\@)[^\]]*\z/;
my $ACTION_OPEN_RE1     = qr/(?:🮇|\|)\s*➥\s+[A-Za-z][^()]*\z/;
my $ACTION_OPEN_RE2     = qr/(?:🮇|\|)\s*[-*]\s+(?:View|Playbook|Source|Action|Silence)[^()]*\z/i;
my $CARD_CTX_RE         = qr/^\s*(?:$TS_PAT\s+)?(?:$CLEAN_TAG_PAT|\[(?i:FIRING|RESOLVED)(?::\d+)?\])/;
my $BARE_URL_END_RE     = qr/(?<!\S)https?:\/\/\S+\z/;

# Matches an unclosed wrapped URL (allowing balanced or unfinished internal parens);
# kept separate from \(\s*\z so Perl can fast-scan for the literal "(http" prefix.
my $UNCLOSED_HTTP_URL_PAT = qr{
    \( https?://
    (?>
        [^()]+
        |
        \( (?> (?&UNC) \)? )
    )*
    \z
    (?(DEFINE)
        (?<UNC>
            (?>
                [^()]+
                |
                \( (?> (?&UNC) \)? )
            )*
        )
    )
}x;

# Matches an unclosed outer parenthesis on description text
my $UNCLOSED_PAREN_PAT = qr{
    \(
    (?>
        [^()]+
        |
        \( (?> (?&UNC) \)? )
    )*
    \z
    (?(DEFINE)
        (?<UNC>
            (?>
                [^()]+
                |
                \( (?> (?&UNC) \)? )
            )*
        )
    )
}x;

my $PD_ID_PAT               = qr/(?:P[A-Z0-9]{6}|Q[A-Z0-9]{13})/;
my $STATUS_PAT              = qr/(?:🚨 TRIGGERED|(?:🆗|🟠) ACKNOWLEDGED|(?:‼|‼️|!!) UNACKNOWLEDGED|📤 ESCALATED|📥 (?:RE)?ASSIGNED|💤 SNOOZED|✅ RESOLVED)/;
my $URL_PD_ID_RE            = qr{incidents/($PD_ID_PAT)\b};
my $TABLE_PD_ID_RE          = qr/\A(?:🮇|\|)\s*($PD_ID_PAT)\b/;
my $THREAD_PD_ID_RE         = qr/\A($PD_ID_PAT)\b/;
my $STATUS_CAPTURE_RE       = qr/($STATUS_PAT)/;
my $STATUS_PD_ID_RE         = qr/($PD_ID_PAT)\s+.*?($STATUS_PAT)/;
my $ID_BEFORE_STATUS_RE     = qr/\b$PD_ID_PAT\s+$STATUS_PAT/;
my $STATUS_BEFORE_ID_RE     = qr/$STATUS_PAT\s+$PD_ID_PAT\b/;
my $COMPACT_PD_LINK_RE      = qr/(?:🮇|\|)\s*➥\s*PagerDuty\s*\(/;
my $DESC_SNOOZED_PREFIX_RE  = qr/^($FMT_RE)Snoozed\s+/i;
my $DESC_RESOLVED_PREFIX_RE = qr/^(?:[^\s:]+:\s+)?${FMT_RE}Resolved\s+(?:by|through)\b/i;
my $COLOR_OPEN_RE  = qr/(?:\x03\d{1,2}(?:,\d{1,2})?|\x04[0-9a-fA-F]{6}(?:,[0-9a-fA-F]{6})?)+/;
# Matches a trailing matterircd reply quote with optional IRC formatting; requires balanced
# parentheses (plus up to 5 unclosed '(' from truncated previews) so mid-line "(re @...)"
# text cannot match across into a trailing "(AlertName)" or URL parenthesis.
my $REPLY_QUOTE_RE = qr{
    (?|
        \s+ ($FMT_RE) ()
        |
        ($COLOR_OPEN_RE) \s+ ($FMT_RE)
        |
        ^ ($FMT_RE) ()
    )
    (
        \(
        $FMT_RE
        re\s+
        $FMT_RE
        \@
        (?&RPAREN)
        (?> \( (?&RPAREN) ){0,5}
        \)
        $FMT_RE
    )
    \s*\z
    (?(DEFINE)
        (?<RPAREN>
            (?>
                [^()]+
                |
                \( (?> (?&RPAREN) ) \)
            )*
        )
    )
}x;

my $IRC_LINK_OPEN  = qr/(?:[\x02\x11\x16\x1d\x1e\x1f]|\x03\d{1,2}(?:,\d{1,2})?|\x04[0-9a-fA-F]{6}(?:,[0-9a-fA-F]{6})?)*/;
my $IRC_LINK_CLOSE = qr/[\x02\x03\x04\x0f\x11\x16\x1d\x1e\x1f]*/;
my $URL_CHAR       = qr/[^\s()\x02\x03\x04\x0f\x11\x16\x1d\x1e\x1f]/;
my $ACTION_LINK_RE = qr{
    ➥\s+
    ($IRC_LINK_OPEN)
    [^\x02\x03\x04\x0f\x11\x16\x1d\x1e\x1f(\s]
    [^\x02\x03\x04\x0f\x11\x16\x1d\x1e\x1f]*?
    ($IRC_LINK_CLOSE)
    (?:\x20|\xc2\xa0|\x{00a0})+
    ($IRC_LINK_OPEN \( $FMT_RE)
    https?://
    (?>
        $URL_CHAR+
        |
        \( (?> (?&BURL) ) \)
    )+
    ($FMT_RE \) $IRC_LINK_CLOSE)
    (?(DEFINE)
        (?<BURL>
            (?>
                $URL_CHAR+
                |
                \( (?> (?&BURL) ) \)
            )*
        )
    )
}x;

sub _has_unclosed_url {
    my ($t) = @_;
    return 0 if index($t, '(') < 0;
    return (index($t, '(http') >= 0 && $t =~ $UNCLOSED_HTTP_URL_PAT) || $t =~ /\(\s*\z/;
}

sub _needs_no_join_sep {
    my ($clean_prev) = @_;
    return _has_unclosed_url($clean_prev)
        || (index($clean_prev, '://') >= 0 && $clean_prev =~ $BARE_URL_END_RE);
}

sub _extract_tid_from_leading {
    my ($leading, $target, $server_tag) = @_;
    return undef unless length($leading) && substr($leading, 0, 1) eq '[';

    my $tid;
    if ($leading =~ /\A\[(?:->|↪)?\@\@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/) {
        $tid = $1;
    } elsif ($leading =~ /\A\[(?:->|↪)([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.|\]|,)/) {
        $tid = $1;
    } elsif ($leading =~ /\A\[([0-9a-f]{3}|[0-9a-z]{26}|\$[0-9A-Za-z\-_\.]{1,43}|[0-9a-z]{1,25}(?:…|\.\.\.))\]/) {
        $tid = $1;
        $tid =~ s/(?:…|\.\.\.)\z//;
    }
    return undef unless defined $tid;

    $tid = resolve_thread_id($target, $tid);

    # Expand cached thread ID prefixes only when uniquely matching a canonical ID
    my $map = defined($server_tag) ? $THREAD_PD_MAP{$server_tag} : undef;
    if ($tid && !is_canonical_tid($tid) && $map && !exists $map->{$tid}) {
        my $match;
        for my $k (keys %$map) {
            next unless index($k, $tid) == 0 && is_canonical_tid($k);
            if (defined $match) {
                $match = undef;
                last;
            }
            $match = $k;
        }
        $tid = $match if defined $match;
    }
    return $tid;
}

sub _is_line_open {
    my ($s, $latest, $clean) = @_;
    my $t = defined($clean) ? $clean : _clean_text($s);

    # Genuine unclosed URL wrapper
    return 1 if _has_unclosed_url($t);

    # Recognizable incomplete thread tag prefix (anchored at start of message)
    return 1 if index($t, '[') >= 0 && $t =~ $INCOMPLETE_TAG_LINE_RE;

    # Preserves action bullet fragments that wrapped before the target URL
    if (index($t, 'http://') < 0 && index($t, 'https://') < 0
        && (index($t, '🮇') >= 0 || index($t, '|') >= 0)) {
        return 1 if $t =~ $ACTION_OPEN_RE1;
        return 1 if $t =~ $ACTION_OPEN_RE2;
    }

    my $raw_frag = defined($latest) ? $latest : $s;
    my $raw_len = do { use bytes; length($raw_frag // '') };
    return 0 if $raw_len < 350;

    # Long bare URLs split across IRC lines (checks accumulated text for URL, raw latest fragment for length)
    return 1 if index($t, '://') >= 0 && $t =~ $BARE_URL_END_RE;

    # Long card prose with unclosed description parenthesis (restricted to recognized card headers)
    return 1 if index($t, '(') >= 0 && $t =~ $UNCLOSED_PAREN_PAT && $t =~ $CARD_CTX_RE;

    return 0;
}

sub _join_messages {
    my ($prev, $curr) = @_;
    return $prev . $curr if $prev =~ /\s\z/;
    my $clean_prev = _clean_text($prev);
    my $sep = (_needs_no_join_sep($clean_prev)
            || (index($prev, '[') >= 0 && $prev =~ $INCOMPLETE_TAG_FMT_RE)) ? '' : ' ';
    return $prev . $sep . $curr;
}

sub timer_rejoin_flush {
    my ($key) = @_;
    my $st = delete $REJOIN_BUFFER{$key} or return;
    $st->{timer} = undef;
    local $REJOINING = 1;
    Irssi::signal_emit('message public', $st->{server}, $st->{msg}, $st->{nick}, $st->{address}, $st->{target});
}

sub _compact_format_card {
    my ($lines) = @_;
    my ($main, @block_lines);
    foreach my $l (@$lines) {
        # Anchored prefix check prevents descriptions with '|' from matching
        if ((index($l, '🮇') >= 0 || index($l, '|') >= 0) && $l =~ $BLOCK_PREFIX) {
            push @block_lines, $l;
        } elsif (!$main) {
            $main = $l;
        }
    }
    return @$lines unless @block_lines;

    # Main line: extract replay timestamp, thread tag, description, and PagerDuty URL
    my ($ts, $tag, $pd_url, $desc, $reply_quote) = ('', '', '', '', '');
    if ($main) {
        my $m = $main;
        $m =~ s/$SPACE_RE/ /g;
        if (index($m, '@') >= 0 && index($m, '(') >= 0 && $m =~ s/$REPLY_QUOTE_RE//) {
            $reply_quote = $1 . $2 . $3;
        }

        # Extract replay timestamp ([YYYY-MM-DD HH:MM], [H:MM], or H:MM>)
        if ($m =~ s/$LEAD_TS_FMT_RE//) {
            $ts = $1;
        }

        # Preserve the full thread token for downstream handlers
        if ($m =~ s/$LEAD_TAG_FMT_RE//) {
            $tag = $1;
        }

        if (index($m, '(') >= 0 && $m =~ s/\s*\((https?:\/\/[^\s()]+)\)\s*\z//) {
            $pd_url = $1;
        }
        $m =~ s/^\s+|\s+$//g;
        $desc = $m;
    }

    # Single-pass parse of the first block line for bullet prefix, fallback ts/tag, and colored bar
    my $bar = "🮇 ";
    my ($block_ts, $block_tag) = ('', '');
    if (@block_lines) {
        my $bl0 = $block_lines[0];
        $bl0 =~ s/$SPACE_RE/ /g;
        if ($bl0 =~ s/$LEAD_TS_FMT_RE//) {
            $block_ts = $1;
            $ts = $block_ts unless length($ts);
        }
        if ($bl0 =~ s/$LEAD_TAG_FMT_RE//) {
            $block_tag = $1;
            $tag = $block_tag unless length($tag);
        }
        if ($bl0 =~ $LEAD_BAR_CAPTURE_RE) {
            $bar = $1;
            $bar =~ s/^\s+|\s+$//g;
            $bar .= "\x0f" unless substr($bar, -1) eq "\x0f";
            $bar .= " ";
        }
    }

    # Filter block lines: OMIT table header, table row, and Actions title.
    #    KEEP everything else and seamlessly stitch wrapped continuation lines!
    my ($alert_id, $raw_alert_id, $status, $assignee) = ('', '', '', '');
    my (@table_headers, @extra_fields);
    my $saw_table = 0;
    my $in_table_row = 0;
    my $in_actions = 0;
    my @kept_lines;

    foreach my $bl (@block_lines) {
        my $content = $bl;
        $content =~ s/$SPACE_RE/ /g;

        # Strip leading whitespace accepted by classifier before removing prefixes
        $content =~ s/^\s+//;
        $content =~ s/$STRIP_TS_FMT_RE//;
        $content =~ s/$STRIP_TAG_FMT_RE//;
        $content =~ s/$STRIP_BAR_FMT_RE//;
        $content =~ s/^\s+|\s+$//g;

        # Extract trailing thread reply quote (preserving IRC color codes) before table/link parsing
        if (index($content, '@') >= 0 && index($content, '(') >= 0 && $content =~ s/$REPLY_QUOTE_RE//) {
            $reply_quote = $1 . $2 . $3;
            $content =~ s/\s+$//;
        }
        next if $content eq '';

        my $clean = _strip_irc_fmt($content);
        $clean =~ s/^\s+|\s+$//g;

        # Omit Table header (\x02Alert ID ... Status ... Assignee\x02) and record column order
        if ($clean =~ /^Alert ID\s{2,}/) {
            @table_headers = split(/\s{2,}/, $clean);
            $saw_table = 1;
            $in_table_row = 1;
            next;
        }

        # Omit Table data row (dynamically parse by header, preserve extra fields)
        if ($in_table_row) {
            my @parts = split(/\s{2,}/, $content);
            if (@parts >= 2) {
                for my $i (0 .. $#table_headers) {
                    my $val = $parts[$i];
                    next unless defined $val;
                    my $h = $table_headers[$i];
                    if ($h =~ /^Alert ID/i) {
                        my $aid = _strip_irc_fmt($val);
                        $aid =~ s/^\s+|\s+$//g;
                        $raw_alert_id = $aid;
                        $alert_id = length($aid) ? "\x02$aid\x02" : '';
                    } elsif ($h =~ /^Status/i) {
                        $status = $val;
                        $status =~ s/^\s+|\s+$//g;
                    } elsif ($h =~ /^Assignee/i) {
                        my $asn = _strip_irc_fmt($val);
                        $asn =~ s/^\s+|\s+$//g;
                        $assignee = ($asn !~ /^(?:\@\s*)?\[unknown to me\]$/i) ? $asn : '';
                    } elsif (length $val) {
                        my $extra = _strip_irc_fmt($val);
                        $extra =~ s/^\s+|\s+$//g;
                        push @extra_fields, "($extra)" if length $extra;
                    }
                }
            } else {
                # Preserve unparseable table row rather than silently dropping it
                push @kept_lines, $content;
            }
            $in_table_row = 0;
            next;
        }

        # Omit "Actions" title (\x02Actions\x02) and switch to actions mode
        if ($clean =~ /^Actions\s*$/i) {
            $in_actions = 1;
            next;
        }

        # Exit Actions mode on plain section headings (e.g. Internal Discussion) or bold headings (\x02...\x02)
        if ($clean =~ /^Internal Discussion\s*$/i || $content =~ /^\s*\x02[^\x02\x0f]+(?:\x02\x0f?|\x0f)\s*$/) {
            $in_actions = 0;
            push @kept_lines, $content;
            next;
        }

        if ($in_actions) {
            # In Actions section: start new line on bullet with 2-space action indent; otherwise join
            if ($content =~ s/^(?:➥|\xE2\x80\xA2|[-*])\s*/ ➥ /) {
                push @kept_lines, $content;
            } elsif (@kept_lines) {
                my $sep = ($kept_lines[-1] =~ /\s\z/ || _needs_no_join_sep(_strip_irc_fmt($kept_lines[-1]))) ? '' : ' ';
                $kept_lines[-1] .= $sep . $content;
            } else {
                push @kept_lines, $content;
            }
        } else {
            # Outside Actions section: standardize bullets and stitch unfinished lines
            if ($content =~ s/^(?:➥|\xE2\x80\xA2|[-*])\s*/➥ /) {
                push @kept_lines, $content;
            } elsif (@kept_lines) {
                my $prev_clean = _strip_irc_fmt($kept_lines[-1]);
                if (_is_line_open($kept_lines[-1], undef, $prev_clean)) {
                    my $sep = ($kept_lines[-1] =~ /\s\z/ || _needs_no_join_sep($prev_clean)) ? '' : ' ';
                    $kept_lines[-1] .= $sep . $content;
                } else {
                    push @kept_lines, $content;
                }
            } else {
                push @kept_lines, $content;
            }
        }
    }

    # Avoid re-compacting messages already formatted by a prior pass or another script
    if (!$saw_table) {
        my $clean_main = defined($main) ? _clean_text($main) : '';
        return @$lines if $clean_main =~ $ID_BEFORE_STATUS_RE
            || $clean_main =~ $STATUS_BEFORE_ID_RE;
        for my $bl (@block_lines) {
            return @$lines if index($bl, 'PagerDuty') >= 0 && _clean_text($bl) =~ $COMPACT_PD_LINK_RE;
        }
    }

    # Restore status colors (and bold/italics) when not already color-coded
    if (length($status) && $status !~ /(?:\x03|\x04|\x1b\[)/) {
        my $clean_status = _strip_irc_fmt($status);
        $clean_status =~ s/^\s+|\s+$//g;

        if ($clean_status =~ /\bUNACKNOWLEDGED\b/) {
            $status = "\x02\x0304$clean_status\x0f";
        } elsif ($clean_status =~ /\bACKNOWLEDGED\b/) {
            $clean_status =~ s/🆗/🟠/;
            $status = "\x02\x0353$clean_status\x0f";
        } elsif ($clean_status =~ /\bRESOLVED\b/) {
            $status = "\x02\x0303$clean_status\x0f";
        } elsif ($clean_status =~ /\bESCALATED\b/) {
            $status = "\x02\x0347$clean_status\x0f";
        } elsif ($clean_status =~ /\b(?:RE)?ASSIGNED\b/) {
            $status = "\x02\x0308$clean_status\x0f";
        } elsif ($clean_status =~ /\bSNOOZED\b/) {
            $status = "\x02\x0312$clean_status\x0f";
        } elsif ($clean_status =~ /\bTRIGGERED\b/) {
            $status = "\x02\x1d\x0304$clean_status\x0f";
        } elsif ($status !~ /\x02/) {
            $status =~ s/\x0f+$//;
            $status = "\x02$status\x0f";
        }
    }

    # Strip redundant leading incident ID + status or "Snoozed " echoed in fallback headers
    if ($saw_table && length($desc) && length($alert_id) && length($status)) {
        if (length($raw_alert_id) && index($desc, $raw_alert_id) >= 0) {
            $desc =~ s/^((?:[^\s:]+:\s+)?)$FMT_RE\Q$raw_alert_id\E$FMT_RE\s+$FMT_RE$STATUS_PAT$FMT_RE\s*/$1/;
        }
        $desc =~ s/$DESC_SNOOZED_PREFIX_RE/$1/ if $status =~ /\bSNOOZED\b/;
    }

    # Construct compact output matching historical templates
    my @out;
    my $first;
    my $lead = join(' ', grep { length($_) } ($ts, $tag, $alert_id, $status));

    if (length($assignee)) {
        (my $asn_nick = $assignee) =~ s/^\@//;
        if ($status =~ /\b(?:ACKNOWLEDGED|RESOLVED)\b/) {
            if ($status =~ /\bRESOLVED\b/ && $desc =~ $DESC_RESOLVED_PREFIX_RE) {
                $first = join(' ', grep { length($_) } ($lead, $desc, @extra_fields));
            } else {
                # Template: {id} {status} by {assignee} : {desc} [{extra}]
                $first = join(' ', grep { length($_) } ($lead, "by $assignee :", $desc, @extra_fields));
            }
        } elsif ($status =~ /\bSNOOZED\b/ && index(lc($desc), lc($asn_nick)) >= 0
                 && $desc =~ /^(?:[^\s:]+:\s+)?${FMT_RE}(?:Snoozed\s+)?by\s+\@?\Q$asn_nick\E\b/i) {
            $first = join(' ', grep { length($_) } ($lead, $desc, @extra_fields));
        } else {
            # Template: {id} {status} {desc} @ {assignee} [{extra}]
            my $asn_str = ($assignee =~ /^@/) ? $assignee : "@ $assignee";
            $first = join(' ', grep { length($_) } ($lead, $desc, $asn_str, @extra_fields));
        }
    } else {
        $first = join(' ', grep { length($_) } ($lead, $desc, @extra_fields));
    }
    push @out, $first if length($first);

    my $bullet_pfx = join(' ', grep { length($_) } ($block_ts, $block_tag));
    $bullet_pfx .= " " if length($bullet_pfx);

    if (length($pd_url)) {
        my ($lbl_open, $lbl_close, $url_open, $url_close) = ("\x1d\x1f", "\x1f\x1d", "(", ")");

        for my $l (@kept_lines) {
            if (index($l, '➥') >= 0 && index($l, '://') >= 0 && $l =~ $ACTION_LINK_RE) {
                ($lbl_open, $lbl_close, $url_open, $url_close) = ($1, $2, $3, $4);
                last;
            }
        }

        push @out, "${bullet_pfx}${bar} ➥ ${lbl_open}PagerDuty${lbl_close} ${url_open}${pd_url}${url_close}";
    }
    foreach my $l (@kept_lines) {
        push @out, "${bullet_pfx}${bar}$l";
    }

    if (length($reply_quote) && @out) {
        $out[-1] .= " $reply_quote";
    }

    return @out;
}

my $HAS_MONOTONIC = do { local $@; defined eval { Time::HiRes::clock_gettime(Time::HiRes::CLOCK_MONOTONIC()) } };

sub _now_sec {
    return $HAS_MONOTONIC
        ? Time::HiRes::clock_gettime(Time::HiRes::CLOCK_MONOTONIC())
        : Time::HiRes::time();
}

my %COMPACT_ACTIVE_TID;

sub compact_timer_flush {
    my ($key, $force) = @_;
    my $st = delete $COMPACT_BUFFER{$key} or return;
    if ($force) {
        Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
    }
    $st->{timer} = undef;

    # Coalesced debounce: if more lines arrived after this timer was armed, wait for remaining delta
    if (!$force && defined $st->{deadline}) {
        my $now = _now_sec();
        my $rem = $st->{deadline} - $now;
        if ($rem >= 0.010) {
            my $max_ms  = get_compact_timeout();
            my $wait_ms = int($rem * 1000 + 0.5);
            if ($wait_ms > $max_ms) {
                $wait_ms = $max_ms;
                $st->{deadline} = $now + $max_ms / 1000;
            }
            $wait_ms = 10 if $wait_ms < 10;
            $COMPACT_BUFFER{$key} = $st;
            $st->{timer} = Irssi::timeout_add_once($wait_ms, 'compact_timer_flush', $key);
            return;
        }
    }

    # Coordinate compact deadline: if an unfinished line belonging to this card is
    # still held by the rejoin timer, defer flush and let rejoining finish through
    # the normal handler.
    my $rejoin_key = $st->{channel_key};
    if (!$force && defined($rejoin_key) && exists $REJOIN_BUFFER{$rejoin_key}
        && defined $REJOIN_BUFFER{$rejoin_key}->{compact_key}
        && $REJOIN_BUFFER{$rejoin_key}->{compact_key} eq $key) {
        my $ms = get_compact_timeout();
        $st->{deadline} = _now_sec() + $ms / 1000;
        $COMPACT_BUFFER{$key} = $st;
        $st->{timer} = Irssi::timeout_add_once($ms, 'compact_timer_flush', $key);
        return;
    }

    # Clear active thread only if flushed buffer owns it
    if (exists $st->{channel_key} && defined $st->{tid}) {
        if (defined $COMPACT_ACTIVE_TID{$st->{channel_key}} &&
            $COMPACT_ACTIVE_TID{$st->{channel_key}} eq $st->{tid}) {
            delete $COMPACT_ACTIVE_TID{$st->{channel_key}};
        }
    }

    my @lines = _compact_format_card($st->{lines});
    return unless @lines;

    # Re-emit through message public so downstream handlers receive alerts
    local $COMPACT_EMITTING = 1;
    foreach my $l (@lines) {
        Irssi::signal_emit('message public', $st->{server}, $l, $st->{nick}, $st->{address}, $st->{target});
    }
}

sub signal_message_public {
    my ($server, $msg, $nick, $address, $target) = @_;

    # Allow compact re-emitted lines to pass straight through to Irssi display
    return if $COMPACT_EMITTING;
    return unless $server && defined($msg) && defined($nick) && defined($target);

    # Fast-exit non-bot traffic before Irssi XS server/chatnet lookups
    _ensure_bot_nick();
    my $nick_lc = lc($nick);
    my $target_lc;
    if ($nick_lc ne $BOT_NICK_LC) {
        return unless index($nick_lc, $BOT_NICK_PREFIX) == 0;
        $target_lc = lc($target);
        return unless $target_lc eq '&messages';
    }
    return unless chatnet_enabled($server);

    $target_lc //= lc($target);
    my $server_tag = $server->{tag};
    # Include sender nick in the rejoin key to keep &messages streams separate
    my $key = ($server_tag // '') . "/$target_lc/$nick_lc";
    my $tid;
    my $clean_msg;

    # Line Healing (Rejoin split URLs and action bullets) - active in ALL bot channels
    if (get_rejoin_urls() && !$REJOINING) {
        my $st = $REJOIN_BUFFER{$key};
        my $join_count = 1;
        my $latest_fragment = $msg;
        my $still_open = 0;
        $clean_msg = _clean_text($msg);

        if ($st) {
            # If waiting on an open line and current message is not a new post/header, stitch them
            my $clean_prefix = $clean_msg;
            $clean_prefix =~ s/$LEAD_TS_RE//;
            if ($clean_prefix !~ $NEW_MSG_BOUNDARY) {
                Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
                my $cont_msg = $msg;
                $cont_msg =~ s/$STRIP_TS_FMT_RE//;
                $msg = _join_messages($st->{msg}, $cont_msg);
                $join_count = ($st->{count} // 1) + 1;
                $latest_fragment = $cont_msg;
                delete $REJOIN_BUFFER{$key};

                $clean_msg = _clean_text($msg);
                unless ($join_count < 5 && _is_line_open($msg, $latest_fragment, $clean_msg)) {
                    local $REJOINING = 1;
                    Irssi::signal_emit('message public', $server, $msg, $nick, $address, $target);
                    Irssi::signal_stop();
                    return;
                }
                $still_open = 1;
            } else {
                Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
                timer_rejoin_flush($key);
            }
        }

        if ($still_open || _is_line_open($msg, $latest_fragment, $clean_msg)) {
            my $ms = get_rejoin_timeout();
            my $pending_compact_key;

            if (get_compact_format()) {
                get_pagerduty_channel();
                my $is_pd_chan       = ($target_lc eq $PD_CHANNEL_LC && $nick_lc eq $BOT_NICK_LC);
                my $is_messages_chan = ($target_lc eq '&messages' && $nick_lc eq ($BOT_MESSAGES_NICK_LC //= "$BOT_NICK_LC/$PD_CHANNEL_LC"));

                if ($is_pd_chan || $is_messages_chan) {
                    my $is_block = ((index($msg, '🮇') >= 0 || index($msg, '|') >= 0) && $msg =~ $BLOCK_PREFIX) ? 1 : 0;

                    # Extract thread IDs only from leading tags after optional timestamp
                    my $leading = $clean_msg;
                    $leading =~ s/^\s+//;
                    $leading =~ s/$LEAD_TS_RE//;
                    my $line_tid = _extract_tid_from_leading($leading, $target, $server_tag);

                    if ($is_block) {
                        $line_tid //= $COMPACT_ACTIVE_TID{$key};
                    }
                    $pending_compact_key = $key . '/' . ($line_tid // 'notid');
                }
            }

            $REJOIN_BUFFER{$key} = {
                server      => $server,
                msg         => $msg,
                nick        => $nick,
                address     => $address,
                target      => $target,
                compact_key => $pending_compact_key,
                count       => $join_count,
                timer       => Irssi::timeout_add_once($ms, 'timer_rejoin_flush', $key),
            };
            Irssi::signal_stop();
            return;
        }
    }

    # Restrict PagerDuty caching and compact formatting to #is-pagerduty and &messages
    get_pagerduty_channel();
    my $is_pd_chan       = ($target_lc eq $PD_CHANNEL_LC && $nick_lc eq $BOT_NICK_LC);
    my $is_messages_chan = ($target_lc eq '&messages' && $nick_lc eq ($BOT_MESSAGES_NICK_LC //= "$BOT_NICK_LC/$PD_CHANNEL_LC"));
    return unless ($is_pd_chan || $is_messages_chan);

    my $compact_enabled = get_compact_format();
    return if !$compact_enabled && $is_messages_chan;

    $clean_msg //= _clean_text($msg);
    if (index($clean_msg, '(re ') >= 0) {
        _ensure_bot_quote_res();
        $clean_msg =~ s/$BOT_QUOTE_RE1//g;
        $clean_msg =~ s/$BOT_QUOTE_RE2//g;
    }

    # Prevent historical replay from modifying the live incident cache
    my $leading_tag_msg = $clean_msg;
    $leading_tag_msg =~ s/^\s+//;
    my $has_leading_ts = ($leading_tag_msg =~ s/$LEAD_TS_RE//) ? 1 : 0;
    my $is_replay = ($is_messages_chan || $has_leading_ts) ? 1 : 0;
    return if !$compact_enabled && $is_replay;

    # Extract thread ID only from leading tag after optional timestamp
    $tid = _extract_tid_from_leading($leading_tag_msg, $target, $server_tag);
    my $explicit_tid = $tid;

    if ($is_pd_chan && !$is_replay) {
        my $message_content = $clean_msg;
        if ($explicit_tid) {
            $message_content =~ s/\A\[(?:->|↪)?(?:\@\@)?(?:[0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.)?(?:,[^\]]+)?\]\s*//;
        }

        my $pd_id;
        my $cache = ($PD_CACHE{$server_tag} //= []);

        # Wrapped lines must arrive promptly; unrelated posts must not inherit stale context.
        if (exists $PENDING_SINCE{$server_tag} && time - $PENDING_SINCE{$server_tag} > 5) {
            $PENDING_PD_ID{$server_tag} = undef;
            $PENDING_TID{$server_tag} = undef;
            delete $PENDING_SINCE{$server_tag};
        }
        if ($tid && !$PENDING_TID{$server_tag}) {
            $PENDING_PD_ID{$server_tag} = undef;
            delete $PENDING_SINCE{$server_tag};
        }

        # Clear pending continuation if explicit thread context changes; carry pending thread on untagged continuations
        if ($PENDING_TID{$server_tag} && defined($tid)) {
            if (is_thread_alias($server_tag, $tid, $PENDING_TID{$server_tag})) {
                if (length($tid) > length($PENDING_TID{$server_tag})) {
                    $PENDING_TID{$server_tag} = $tid;
                } else {
                    $tid = $PENDING_TID{$server_tag};
                }
            } else {
                $PENDING_PD_ID{$server_tag} = undef;
                delete $PENDING_SINCE{$server_tag};
            }
        }
        if ($tid) {
            $PENDING_TID{$server_tag} = $tid;
        } else {
            $tid = $PENDING_TID{$server_tag};
        }

        my $has_table_marker = (index($message_content, '🮇') == 0 || index($message_content, '|') == 0) ? 1 : 0;
        my ($url_pd_id)      = (index($clean_msg, 'incidents/') >= 0) ? ($clean_msg =~ $URL_PD_ID_RE) : ();
        my ($table_pd_id)    = $has_table_marker ? ($message_content =~ $TABLE_PD_ID_RE) : ();
        my ($message_status) = $message_content =~ $STATUS_CAPTURE_RE;
        my ($status_pd_id, $raw_status) = defined($message_status) ? ($message_content =~ $STATUS_PD_ID_RE) : ();
        my $thread_pd_id;
        $thread_pd_id = $1 if $explicit_tid && !$has_table_marker
            && $message_content =~ $THREAD_PD_ID_RE;
        my $recognized_pd_id = $status_pd_id || $table_pd_id || $url_pd_id || $thread_pd_id;
        my $has_pd_id = defined $recognized_pd_id;
        if ($PENDING_PD_ID{$server_tag} && !$has_pd_id && !$has_table_marker
            && !($explicit_tid && $PENDING_TID{$server_tag}
                && is_thread_alias($server_tag, $explicit_tid, $PENDING_TID{$server_tag}))) {
            $PENDING_PD_ID{$server_tag} = undef;
            $PENDING_TID{$server_tag} = undef;
            delete $PENDING_SINCE{$server_tag};
        }

        # Track pending incident ID from a URL, table row, or status-bearing line
        if ($recognized_pd_id && index($clean_msg, 'Alert ID') < 0) {
            if ($PENDING_PD_ID{$server_tag} && $PENDING_PD_ID{$server_tag} ne $recognized_pd_id) {
                $tid = $PENDING_TID{$server_tag} = undef unless $explicit_tid;
                delete $PENDING_SINCE{$server_tag};
            }
            $PENDING_PD_ID{$server_tag} = $recognized_pd_id;
            set_thread_pd_map($server_tag, $tid, $PENDING_PD_ID{$server_tag});
        }

        # Clean up resolved PagerDuty incident from cache (same-line or wrapped table)
        if (($status_pd_id && $raw_status eq '✅ RESOLVED') || ($PENDING_PD_ID{$server_tag} && index($clean_msg, '✅ RESOLVED') >= 0)) {
            my $resolved_id = $status_pd_id || $PENDING_PD_ID{$server_tag};
            set_thread_pd_map($server_tag, $tid, $resolved_id);
            if (is_pd_id_mapped($server_tag, $resolved_id)) {
                $PD_STATUS{$server_tag}{$resolved_id} = '✅ RESOLVED';
            } else {
                delete $PD_STATUS{$server_tag}{$resolved_id};
            }
            $PENDING_PD_ID{$server_tag} = undef;
            $PENDING_TID{$server_tag}   = undef;
            for my $i (0 .. $#$cache) {
                if ($cache->[$i] && ($cache->[$i] eq $resolved_id)) {
                    splice(@$cache, $i, 1);
                    $PD_CACHE_INDEX{$server_tag} = 0;
                    last;
                }
            }
        }
        # Match active PagerDuty incidents to populate cache (same-line or wrapped table)
        elsif ($status_pd_id && $raw_status ne '✅ RESOLVED') {
            $pd_id = $status_pd_id;
            $PD_STATUS{$server_tag}{$pd_id} = (index($raw_status, 'UNACKNOWLEDGED') >= 0) ? '‼️ UNACKNOWLEDGED' : $raw_status;
            set_thread_pd_map($server_tag, $tid, $pd_id);
            $PENDING_PD_ID{$server_tag} = undef;
            $PENDING_TID{$server_tag}   = undef;
        }
        elsif ($PENDING_PD_ID{$server_tag} && $message_status && $message_status ne '✅ RESOLVED') {
            $pd_id = $PENDING_PD_ID{$server_tag};
            $raw_status = $message_status;
            $PD_STATUS{$server_tag}{$pd_id} = (index($raw_status, 'UNACKNOWLEDGED') >= 0) ? '‼️ UNACKNOWLEDGED' : $raw_status;
            set_thread_pd_map($server_tag, $tid, $pd_id);
            $PENDING_PD_ID{$server_tag} = undef;
            $PENDING_TID{$server_tag}   = undef;
        }

        if ($PENDING_PD_ID{$server_tag} || $PENDING_TID{$server_tag}) {
            $PENDING_SINCE{$server_tag} //= time;
        } else {
            delete $PENDING_SINCE{$server_tag};
        }

        if ($pd_id) {
            # Reset search index on changes.
            if ($cache->[0] && ($cache->[0] ne $pd_id)) {
                $PD_CACHE_INDEX{$server_tag} = 0;
            }

            # Make sure it doesn't already exist in the cache.
            for my $i (0 .. $#$cache) {
                if ($cache->[$i] && ($cache->[$i] eq $pd_id)) {
                    splice(@$cache, $i, 1);
                    last;
                }
            }
            # Store most recently seen PagerDuty incidents at the start.
            unshift(@$cache, $pd_id);
            # Remove last seen PagerDuty incidents if reached max. cache size.
            my $max_cache = get_pagerduty_cache_size();
            while (scalar(@$cache) > $max_cache) {
                my $popped = pop(@$cache);
                if ($popped && !is_pd_id_mapped($server_tag, $popped)) {
                    delete $PD_STATUS{$server_tag}{$popped};
                }
            }
        }
    }

    # Presentation Layer (Buffer card if compact format enabled)
    if ($compact_enabled) {
        # Avoid re-buffering output already compacted by is-pd-bot-compact.pl (status before ID);
        # ID-before-status lines (e.g. say_incident_rs_status) stay buffered so table blocks remain attached.
        if ($clean_msg =~ $STATUS_BEFORE_ID_RE && $clean_msg !~ $CLEAN_BLOCK_PREFIX) {
            return;
        }

        # Check block prefix at the valid anchor position
        my $is_block = ((index($msg, '🮇') >= 0 || index($msg, '|') >= 0) && $msg =~ $BLOCK_PREFIX) ? 1 : 0;

        # Track card thread independently of cache state so subsequent lines keep their thread
        if ($is_block) {
            $tid //= $COMPACT_ACTIVE_TID{$key};
        }

        my $compact_key = $key . '/' . ($tid // 'notid');
        my $st = $COMPACT_BUFFER{$compact_key};

        if ($st && $is_block) {
            # Bound buffer to prevent unbounded memory growth
            if (@{$st->{lines}} < 50) {
                push @{$st->{lines}}, $msg;
            } else {
                compact_timer_flush($compact_key, 1);
                return;
            }
        } else {
            compact_timer_flush($compact_key, 1) if $st;
            # Install replacement state after flushing the old card
            if (!$is_block) {
                if (defined $tid) {
                    $COMPACT_ACTIVE_TID{$key} = $tid;
                } else {
                    delete $COMPACT_ACTIVE_TID{$key};
                }
            }

            $st = $COMPACT_BUFFER{$compact_key} = {
                server      => $server,
                nick        => $nick,
                address     => $address,
                target      => $target,
                channel_key => $key,
                tid         => $tid,
                lines       => [$msg],
            };
        }

        my $ms = get_compact_timeout();
        $st->{deadline} = _now_sec() + $ms / 1000;
        if (!defined $st->{timer}) {
            $st->{timer} = Irssi::timeout_add_once($ms, 'compact_timer_flush', $compact_key);
        }

        Irssi::signal_stop();
        return;
    }
}
Irssi::signal_add_first('message public', 'signal_message_public');

Irssi::signal_add('server disconnected', sub {
    my ($server) = @_;
    return unless $server && defined $server->{tag};
    my $tag = $server->{tag};
    my $pfx = $tag . '/';
    # Cancel pending rejoin timers before flushing
    for my $k (grep { index($_, $pfx) == 0 } keys %REJOIN_BUFFER) {
        my $st = delete $REJOIN_BUFFER{$k};
        if ($st) {
            Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
            local $REJOINING = 1;
            Irssi::signal_emit('message public', $st->{server}, $st->{msg}, $st->{nick}, $st->{address}, $st->{target});
        }
    }
    # Force-flush pending compact cards (removes each timer once)
    for my $k (grep { index($_, $pfx) == 0 } keys %COMPACT_BUFFER) {
        compact_timer_flush($k, 1);
    }
    for my $k (grep { index($_, $pfx) == 0 } keys %COMPACT_ACTIVE_TID) {
        delete $COMPACT_ACTIVE_TID{$k};
    }
    delete $PENDING_PD_ID{$tag};
    delete $PENDING_TID{$tag};
    delete $PENDING_SINCE{$tag};
});

sub UNLOAD {
    for my $k (keys %REJOIN_BUFFER) {
        my $st = delete $REJOIN_BUFFER{$k};
        next unless $st;
        Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
        if ($st->{server} && $st->{server}->{connected}) {
            local ($REJOINING, $@) = (1, undef);
            eval { Irssi::signal_emit('message public', $st->{server}, $st->{msg}, $st->{nick}, $st->{address}, $st->{target}) };
        }
    }
    for my $k (keys %COMPACT_BUFFER) {
        my $st = $COMPACT_BUFFER{$k};
        if ($st && $st->{server} && $st->{server}->{connected}) {
            local $@;
            eval { compact_timer_flush($k, 1) };
        } else {
            delete $COMPACT_BUFFER{$k};
            Irssi::timeout_remove($st->{timer}) if $st && defined $st->{timer};
        }
    }
    %COMPACT_ACTIVE_TID = ();
}

# Tab auto-completion for PagerDuty incident IDs in cache
sub signal_complete_word_pagerduty {
    my ($complist, $window, $word, $linestart, $want_space) = @_;

    return unless defined($word) && $word =~ /\A[PQ]/i;
    return unless $window && $window->{active} && chatnet_enabled($window->{active_server});
    my $server_tag = $window->{active_server}->{tag};
    return unless defined $server_tag;

    my $pagerduty_channel = get_pagerduty_channel();
    my $active_name       = $window->{active}->{name};
    return unless defined $active_name;
    my $active_name_lc = lc($active_name);
    return unless ($active_name_lc eq $PD_CHANNEL_LC
                   || $active_name_lc eq '&messages'
                   || index($active_name, '@@') == 0);

    my $word_uc = uc($word);
    my %seen;
    # Prioritize thread-mapped incident if replying in a thread context
    my $thread_id;
    if ($linestart && $linestart =~ /^@@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/i) {
        $thread_id = $1;
    } elsif ($active_name =~ /^@@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/i) {
        $thread_id = $1;
    }

    if ($thread_id) {
        my $channel = ($active_name_lc eq $PD_CHANNEL_LC) ? $active_name : $pagerduty_channel;
        my $target_tid = resolve_thread_id($channel, $thread_id);
        my $mapped_id = find_thread_pd_id($server_tag, $target_tid);
        if ($mapped_id && index(uc($mapped_id), $word_uc) == 0) {
            push(@$complist, $mapped_id);
            $seen{$mapped_id} = 1;
        }
    }

    foreach my $pd_id (@{$PD_CACHE{$server_tag} // []}) {
        next if $seen{$pd_id}++;
        push(@$complist, $pd_id) if index(uc($pd_id), $word_uc) == 0;
    }
}
Irssi::signal_add_last('complete word', 'signal_complete_word_pagerduty');

my $PD_CACHE_SEARCH_ENABLED = 0;
my $PD_ADDED = 0;
my $PD_SEPARATOR_ADDED = 0;
my %PD_SEARCH_CONTEXT;

sub reset_pagerduty_search {
    $PD_CACHE_INDEX{$PD_SEARCH_CONTEXT{server}} = 0 if exists $PD_SEARCH_CONTEXT{server};
    $PD_CACHE_SEARCH_ENABLED = 0;
    $PD_ADDED = 0;
    $PD_SEPARATOR_ADDED = 0;
    %PD_SEARCH_CONTEXT = ();
}

sub pagerduty_search_context_matches {
    my ($window, $server, $input, $ctrl_c_pos) = @_;
    return 0 unless $PD_CACHE_SEARCH_ENABLED && $window && $server && $window->{active};
    return 0 unless $window->{refnum} == $PD_SEARCH_CONTEXT{window}
        && $server->{tag} eq $PD_SEARCH_CONTEXT{server}
        && $window->{active}->{name} eq $PD_SEARCH_CONTEXT{target};
    return 1 if $input eq $PD_SEARCH_CONTEXT{input};
    return defined($ctrl_c_pos) && $ctrl_c_pos > 0 && $ctrl_c_pos <= length($input)
        && substr($input, $ctrl_c_pos - 1, 1) eq "\x03"
        && (substr($input, 0, $ctrl_c_pos - 1) . substr($input, $ctrl_c_pos)) eq $PD_SEARCH_CONTEXT{input};
}

Irssi::signal_add('window changed', 'reset_pagerduty_search');
sub signal_pagerduty_window_context_changed {
    my ($window) = @_;
    return unless $window && exists $PD_SEARCH_CONTEXT{window};
    reset_pagerduty_search() if $window->{refnum} == $PD_SEARCH_CONTEXT{window};
}
Irssi::signal_add('window item changed', 'signal_pagerduty_window_context_changed');
Irssi::signal_add('window server changed', 'signal_pagerduty_window_context_changed');

sub cmd_pagerduty_cache_search {
    my ($data, $server, $wi) = @_;

    my $pagerduty_channel = get_pagerduty_channel();
    return unless ref $wi and (lc($wi->{name}) eq lc($pagerduty_channel)
                               || lc($wi->{name}) eq '&messages'
                               || $wi->{name} =~ /^@@/);

    return unless chatnet_enabled($server);

    my $server_tag = $server->{tag};
    my $window = Irssi::active_win();
    return unless $window && $window->{active}
        && $window->{active}->{name} eq $wi->{name}
        && $window->{active_server}
        && $window->{active_server}->{tag} eq $server_tag;

    my $pd_id;
    my $input = Irssi::parse_special('$L');
    reset_pagerduty_search() unless pagerduty_search_context_matches($window, $server, $input);

    # Check if in thread context (prompt starts with @@<id> or inside an @@<id> window)
    my $thread_id;
    if ($input =~ /^@@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/i) {
        $thread_id = $1;
    } elsif ($wi->{name} =~ /^@@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/i) {
        $thread_id = $1;
    }

    if ($thread_id) {
        my $channel = (lc($wi->{name}) eq lc($pagerduty_channel)) ? $wi->{name} : $pagerduty_channel;
        my $target_tid = resolve_thread_id($channel, $thread_id);
        $pd_id = find_thread_pd_id($server_tag, $target_tid);
        return unless $pd_id;
    }

    # If not in thread context, cycle active cache
    my $cache = $PD_CACHE{$server_tag} // [];
    if (!$pd_id && @$cache) {
        $PD_CACHE_INDEX{$server_tag} //= 0;
        $PD_CACHE_INDEX{$server_tag} = 0 if $PD_CACHE_INDEX{$server_tag} > $#$cache;
        $pd_id = $cache->[$PD_CACHE_INDEX{$server_tag}];
        $PD_CACHE_INDEX{$server_tag} += 1;
        if ($PD_CACHE_INDEX{$server_tag} > $#$cache) {
            # Cycle back to the start.
            $PD_CACHE_INDEX{$server_tag} = 0;
        }
    }

    if ($pd_id) {
        $PD_CACHE_SEARCH_ENABLED = 1;

        if (!$PD_ADDED) {
            $PD_SEPARATOR_ADDED = 0;
        }

        # Replace previously inserted standalone PagerDuty incident, or append with spacing
        if (!$PD_ADDED || !($input =~ s/(?<!\S)(P[A-Z0-9]{6}|Q[A-Z0-9]{13})\z/${pd_id}/)) {
            $PD_SEPARATOR_ADDED = ($input =~ /\S$/) ? 1 : 0;
            $input .= ' ' if $PD_SEPARATOR_ADDED;
            $input .= $pd_id;
        }

        # Insert PagerDuty incident from cache.
        Irssi::gui_input_set_pos(0);
        Irssi::gui_input_set($input);

        $PD_ADDED = 1;
        %PD_SEARCH_CONTEXT = (
            window => $window->{refnum},
            server => $server_tag,
            target => $wi->{name},
            input => $input,
        );
    }
};
Irssi::command_bind('pagerduty_cache_search', 'cmd_pagerduty_cache_search');

my $KEY_CTRL_C = 3;
my $KEY_CTRL_U = 21;
my $KEY_ESC    = 27;
my $KEY_RET    = 13;
my $KEY_SPC    = 32;

sub signal_gui_key_pressed {
    my ($key) = @_;

    return unless $PD_CACHE_SEARCH_ENABLED;

    my $server = Irssi::active_server();
    my $input = Irssi::parse_special('$L');
    my $ctrl_c_pos = ($key == $KEY_CTRL_C) ? Irssi::gui_input_get_pos() : undef;
    # Irssi may already have inserted Ctrl+C before this last-priority handler.
    unless (chatnet_enabled($server)
        && pagerduty_search_context_matches(Irssi::active_win(), $server, $input, $ctrl_c_pos)) {
        reset_pagerduty_search();
        return;
    }
    my $ctrl_c_inserted = 0;
    if (defined($ctrl_c_pos) && $input ne $PD_SEARCH_CONTEXT{input}) {
        substr($input, $ctrl_c_pos - 1, 1, '');
        $ctrl_c_inserted = 1;
    }

    if (($key == $KEY_RET) || ($key == $KEY_CTRL_U)) {
        reset_pagerduty_search();
    }

    # Cancel/abort.
    elsif ($key == $KEY_CTRL_C) {
        if ($PD_ADDED) {
            my $pos = Irssi::gui_input_get_pos() - $ctrl_c_inserted;
            if ($PD_SEPARATOR_ADDED) {
                $input =~ s/\s(P[A-Z0-9]{6}|Q[A-Z0-9]{13})$//;
            } else {
                $input =~ s/(P[A-Z0-9]{6}|Q[A-Z0-9]{13})$//;
            }

            $pos = length($input) if $pos > length($input);
            $pos = 0 if $pos < 0;

            # Replace the text in the input box with our modified
            # version, then move cursor positon to where it was
            # without the inserted PagerDuty incident.
            Irssi::gui_input_set($input);
            Irssi::gui_input_set_pos($pos);
        }

        reset_pagerduty_search();
    }
};
Irssi::signal_add_last('gui key pressed', 'signal_gui_key_pressed');
