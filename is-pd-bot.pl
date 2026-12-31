use strict;
use warnings;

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


sub get_pagerduty_cache_size {
    my $legacy = Irssi::settings_get_int('pagerduty_cache_size');
    return $legacy if defined($legacy) && $legacy > 0;
    my $new    = Irssi::settings_get_int('is_pd_bot_pagerduty_cache_size');
    return (defined($new) && $new > 0) ? $new : 20;
}

# Migrate legacy setting if customized
my $legacy_cache_size = Irssi::settings_get_int('pagerduty_cache_size');
if ($legacy_cache_size > 0) {
    if (Irssi::settings_get_int('is_pd_bot_pagerduty_cache_size') == 20) {
        Irssi::settings_set_int('is_pd_bot_pagerduty_cache_size', $legacy_cache_size);
    }
    Irssi::settings_set_int('pagerduty_cache_size', -1);
}

# Cached chatnet check (from matterircd_complete.pl)
my $CHATNETS_RAW;
my %CHATNETS;
my $PD_CHANNEL;
my $BOT_NICK;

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
        $PD_CHANNEL = "#$PD_CHANNEL" unless $PD_CHANNEL =~ /^#/;
    }
    return $PD_CHANNEL;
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

Irssi::signal_add('setup changed', sub { $CHATNETS_RAW = $PD_CHANNEL = $BOT_NICK = $pd_url = undef; });
Irssi::signal_add('setup reread',  sub { $CHATNETS_RAW = $PD_CHANNEL = $BOT_NICK = $pd_url = undef; });

sub _wi_print {
    my ($wi, $msg) = @_;
    if ($wi) {
        $wi->print($msg);
    } else {
        Irssi::print($msg);
    }
}

sub resolve_thread_id {
    my ($target, $id) = @_;
    return $id unless defined $id && length $id;
    $id =~ s/(?:…|\.\.\.)$//;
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
    my @colors = qw(03 04 06 07 09 10 11 12 13);
    my $n = 0;
    $n = ($n * 31 + ord($_)) % scalar(@colors) for split //, lc($id);
    return "\x03" . $colors[$n];
}

sub get_short_thread_len {
    my $len = Irssi::settings_get_int('matterircd_complete_message_thread_id_min')
        || Irssi::settings_get_int('matterircd_complete_shorten_message_thread_id');
    return ($len && $len > 0) ? $len : 5;
}

sub short_thread_id {
    my ($id) = @_;
    return $id unless defined $id && length $id;
    my $len = get_short_thread_len();
    my $thread_m_style = ($id =~ /^[0-9a-f]{3}$/) ? 1 : 0;
    if (($len < 25) && ($thread_m_style != 1) && (length($id) > $len)) {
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

sub is_canonical_tid {
    my ($tid) = @_;
    return 0 unless defined $tid && length $tid;
    return ($tid =~ /^[0-9a-z]{26}$/ || $tid =~ /^\$[0-9A-Za-z\-_\.]{43}$/) ? 1 : 0;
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
    my $status = $PD_STATUS{$server_tag}{$pd_id} // '';
    return index(lc($pd_id), lc($filter)) >= 0 || index(lc($status), lc($filter)) >= 0;
}

sub is_thread_alias {
    my ($server_tag, $tid1, $tid2) = @_;
    return 1 if $tid1 eq $tid2;

    if (index($tid1, $tid2) == 0 || index($tid2, $tid1) == 0) {
        my $short = (length($tid1) < length($tid2)) ? $tid1 : $tid2;

        if ($server_tag && exists $THREAD_PD_MAP{$server_tag}) {
            my @matches = grep {
                index($_, $short) == 0 || index($short, $_) == 0
            } keys %{$THREAD_PD_MAP{$server_tag}};
            my %unique_pds = map { $THREAD_PD_MAP{$server_tag}{$_} => 1 } @matches;
            return 0 if keys %unique_pds > 1;
        }
        return 1;
    }
    return 0;
}

sub find_thread_pd_id {
    my ($server_tag, $target_tid) = @_;
    return undef unless $server_tag && defined($target_tid) && length($target_tid);
    return undef unless exists $THREAD_PD_MAP{$server_tag};

    # Exact match on stored key (full/canonical or existing)
    if (exists $THREAD_PD_MAP{$server_tag}{$target_tid}) {
        return $THREAD_PD_MAP{$server_tag}{$target_tid};
    }

    # If target_tid is already canonical, do not prefix-match other threads
    return undef if is_canonical_tid($target_tid);

    # Unresolved short ID fallback: prefix match against stored full keys
    my @matches = grep {
        index($_, $target_tid) == 0
    } keys %{$THREAD_PD_MAP{$server_tag}};

    my %unique_pds = map { $THREAD_PD_MAP{$server_tag}{$_} => 1 } @matches;
    my @pds = keys %unique_pds;

    return (@pds == 1) ? $pds[0] : undef;
}

sub set_thread_pd_map {
    my ($server_tag, $tid, $pd_id) = @_;
    return unless $server_tag && $tid && $pd_id;
    my $prev_pd_id = $THREAD_PD_MAP{$server_tag}{$tid};

    # If tid is canonical, upgrade any unexpanded shorter prefix stored for this incident
    if (is_canonical_tid($tid) && exists $THREAD_PD_MAP{$server_tag}) {
        for my $k (keys %{$THREAD_PD_MAP{$server_tag}}) {
            if ($k ne $tid && index($tid, $k) == 0 && $THREAD_PD_MAP{$server_tag}{$k} eq $pd_id) {
                delete $THREAD_PD_MAP{$server_tag}{$k};
            }
        }
    }
    @{$THREAD_PD_ORDER{$server_tag}} = grep {
        exists $THREAD_PD_MAP{$server_tag}{$_}
    } @{$THREAD_PD_ORDER{$server_tag} // []};

    $THREAD_PD_MAP{$server_tag}{$tid} = $pd_id;
    # Maintain LRU ordering
    @{$THREAD_PD_ORDER{$server_tag}} = grep {
        $_ ne $tid && exists $THREAD_PD_MAP{$server_tag}{$_}
    } @{$THREAD_PD_ORDER{$server_tag} // []};
    push(@{$THREAD_PD_ORDER{$server_tag}}, $tid);
    if (@{$THREAD_PD_ORDER{$server_tag}} > 50) {
        my $old_tid = shift(@{$THREAD_PD_ORDER{$server_tag}});
        my $old_pd_id = delete $THREAD_PD_MAP{$server_tag}{$old_tid};
        if ($old_pd_id && !(grep { $_ eq $old_pd_id } @{$PD_CACHE{$server_tag} // []}) && !is_pd_id_mapped($server_tag, $old_pd_id)) {
            delete $PD_STATUS{$server_tag}{$old_pd_id};
        }
    }
    if ($prev_pd_id && $prev_pd_id ne $pd_id && !(grep { $_ eq $prev_pd_id } @{$PD_CACHE{$server_tag} // []}) && !is_pd_id_mapped($server_tag, $prev_pd_id)) {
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
            if ($server_tag && exists $THREAD_PD_MAP{$server_tag}) {
                my ($t) = grep { $THREAD_PD_MAP{$server_tag}{$_} eq $pd_id } reverse @{$THREAD_PD_ORDER{$server_tag} // []};
                if ($t) {
                    my $col = thread_color($t);
                    my $short_t = short_thread_id($t);
                    my $pad = ($short_len + 1) - length($short_t);
                    my $pad_str = ' ' x ($pad > 0 ? $pad : 0);
                    $thread_prefix = "${col}[${short_t}]\x0f$pad_str ➜ ";
                }
            }
            _wi_print($wi, "${thread_prefix}$pd_id$status_str ➜ " . get_pagerduty_url() . $pd_id);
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

    my $pending_tid_pd_id = defined($PENDING_TID{$server_tag})
        ? find_thread_pd_id($server_tag, $PENDING_TID{$server_tag}) : undef;
    if ($clear_all
        || (defined($PENDING_PD_ID{$server_tag})
            && grep { $_ eq $PENDING_PD_ID{$server_tag} } @removed)
        || (defined($pending_tid_pd_id)
            && grep { $_ eq $pending_tid_pd_id } @removed)) {
        delete $PENDING_PD_ID{$server_tag};
        delete $PENDING_TID{$server_tag};
        delete $PENDING_SINCE{$server_tag};
    }

    for my $pd_id (@removed) {
        @{$PD_CACHE{$server_tag}} = grep { $_ ne $pd_id } @{$PD_CACHE{$server_tag} // []};
        for my $tid (keys %{$THREAD_PD_MAP{$server_tag} // {}}) {
            delete $THREAD_PD_MAP{$server_tag}{$tid} if $THREAD_PD_MAP{$server_tag}{$tid} eq $pd_id;
        }
        delete $PD_STATUS{$server_tag}{$pd_id};
    }
    @{$THREAD_PD_ORDER{$server_tag}} = grep {
        exists $THREAD_PD_MAP{$server_tag}{$_}
    } @{$THREAD_PD_ORDER{$server_tag} // []};
    $PD_CACHE_INDEX{$server_tag} = 0;

    _wi_print($wi, @removed ? 'Cleared ' . scalar(@removed) . ' PagerDuty incident(s).' : 'No cached PagerDuty incidents matched.');
};
# Using _purge instead of _clear to avoid accidentally clearing on first tab-completion.
Irssi::command_bind('pagerduty_cache_purge', 'cmd_pagerduty_cache_clear');

my %REJOIN_BUFFER;
our $REJOINING = 0;

my %COMPACT_BUFFER;
our $COMPACT_EMITTING = 0;

my $SPACE_RE = qr/(?:\xc2\xa0|\x{a0}|\xe2\x80[\x80-\x8b]|\xe2\x80\xaf|\xe2\x81\x9f|\xe2\xa0\x80|\xe3\x80\x80|\xe3\x85\xa4)/;

# Normalizes multi-byte Unicode spaces (NBSP, Braille blank, Hangul filler, etc.)
sub _clean_text {
    my ($s) = @_;
    return '' unless defined $s;
    $s =~ s/$SPACE_RE/ /g;
    $s =~ s/\x03(?:\d{1,2}(?:,\d{1,2})?)?//g;
    $s =~ s/\x04(?:[0-9a-fA-F]{6}(?:,[0-9a-fA-F]{6})?)?//g;
    $s =~ s/[\x02\x0f\x11\x16\x1d\x1e\x1f]//g;
    return $s;
}

my $FMT_BYTE     = qr/(?:[\x02\x0f\x11\x16\x1d\x1e\x1f]|\x03(?:\d{1,2}(?:,\d{1,2})?)?|\x04(?:[0-9a-fA-F]{6}(?:,[0-9a-fA-F]{6})?)?)/;
my $FMT_RE       = qr/$FMT_BYTE*/;
my $TS_PAT       = qr/(?:\[\d{4}-\d{2}-\d{2} \d{2}:\d{2}(?::\d{2})?\]|\[\d{1,2}:\d{2}(?::\d{2})?\]|\d{1,2}:\d{2}(?::\d{2})?>)/;
my $TID_TOKEN    = qr/(?:(?:->|↪)?\@\@(?:[0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.)?|(?:->|↪)(?:[0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.)?|(?:[0-9a-f]{3}|[0-9a-z]{26}|\$[0-9A-Za-z\-_\.]{43}|[0-9a-z]{1,25}(?:…|\.\.\.)))/;
my $TAG_PAT      = qr/\[$FMT_RE$TID_TOKEN$FMT_RE(?:,(?:$FMT_BYTE|\s)*$TID_TOKEN$FMT_RE)*\]/;
my $BLOCK_PREFIX = qr/^\s*(?:$FMT_RE$TS_PAT$FMT_RE\s+)?(?:$FMT_RE$TAG_PAT$FMT_RE\s+)?$FMT_RE\s*(?:🮇|\||\xF0\x9F\xAE\x87)/;

# Distinguishes genuine bot post boundaries from bracketed/bullet prose continuations
my $INCOMPLETE_TAG   = qr/\[(?:(?:->|↪)(?:\@\@)?|\@\@)[^\]]*/;
my $LOG_ALERT_HEADER = qr/\[(?:FIRING|RESOLVED|WARNING|ERROR|INFO|DEBUG|CRITICAL|ALERT|OK|CRIT|WARN)(?::|\s|\])/i;
my $NEW_MSG_BOUNDARY = qr/^\s*(?:$TAG_PAT|$INCOMPLETE_TAG|$LOG_ALERT_HEADER|(?:\xF0\x9F\xAE\x87|🮇|\|)|(?:➥|\xE2\x9E\xA5)\s)/;

# Matches an unclosed wrapped URL (allowing balanced or unfinished internal parens)
# or an unclosed opening parenthesis before a URL
my $UNCLOSED_URL_PAT = qr{
    (?:
        \( https?://
        (?>
            [^()]+
            |
            \( (?> (?&UNC) \)? )
        )*
        \z
        |
        \(\s*\z
    )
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

# Matches an unclosed wrapped URL, open paren, or bare URL when selecting a join separator
my $URL_SEP_PAT = qr{
    (?:
        \( https?://
        (?>
            [^()]+
            |
            \( (?> (?&UNC) \)? )
        )*
        \z
        |
        \(\s*\z
        |
        (?<!\S)https?://\S+\z
    )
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

my $PD_ID_PAT      = qr/(?:P[A-Z0-9]{6}|Q[A-Z0-9]{13})/;
my $STATUS_PAT     = qr/(?:🚨 TRIGGERED|(?:🆗|🟠) ACKNOWLEDGED|(?:‼|‼️|!!) UNACKNOWLEDGED|📤 ESCALATED|📥 (?:RE)?ASSIGNED|💤 SNOOZED|✅ RESOLVED)/;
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

sub _is_line_open {
    my ($s, $latest) = @_;
    my $t = _clean_text($s);
    my $raw_frag = defined($latest) ? $latest : $s;
    my $raw_len = do { use bytes; length($raw_frag // '') };

    # Genuine unclosed URL wrapper
    return 1 if $t =~ $UNCLOSED_URL_PAT;

    # Recognizable incomplete thread tag prefix (anchored at start of message)
    return 1 if $t =~ /^\s*(?:$TS_PAT\s+)?\[(?:(?:->|↪)(?:\@\@)?|\@\@)[^\]]*$/;

    # Preserves action bullet fragments that wrapped before the target URL
    return 1 if $t =~ /(?:🮇|\|)\s*(?:➥|\xE2\x9E\xA5)\s+[A-Za-z][^()]*$/ && $t !~ /https?:\/\//;
    return 1 if $t =~ /(?:🮇|\|)\s*[-*]\s+(?:View|Playbook|Source|Action|Silence)[^()]*$/i && $t !~ /https?:\/\//;

    # Long bare URLs split across IRC lines (checks accumulated text for URL, raw latest fragment for length)
    return 1 if $raw_len >= 350 && $t =~ /(?:^|\s)https?:\/\/\S+$/;

    # Long card prose with unclosed description parenthesis (restricted to recognized card headers)
    my $is_card_ctx = ($t =~ /^\s*(?:$TS_PAT\s+)?(?:$TAG_PAT|\[(?:FIRING|RESOLVED)(?::\d+)?\])/i);
    return 1 if $is_card_ctx && $raw_len >= 350 && $t =~ $UNCLOSED_PAREN_PAT;

    return 0;
}

sub _join_messages {
    my ($prev, $curr) = @_;
    my $clean_prev = _clean_text($prev);
    my $sep = ($clean_prev =~ $URL_SEP_PAT
            || $prev =~ m{^\s*(?:$FMT_RE$TS_PAT$FMT_RE\s+)?$FMT_RE\[$FMT_RE(?:(?:->|↪)(?:\@\@)?|\@\@)[^\]]*\z}
            || $prev =~ /\s\z/) ? '' : ' ';
    return $prev . $sep . $curr;
}

sub timer_rejoin_flush {
    my ($key) = @_;
    my $st = delete $REJOIN_BUFFER{$key} or return;
    $st->{timer} = undef;
    local $REJOINING = 1;
    Irssi::signal_emit('message public', $st->{server}, $st->{msg}, $st->{nick}, $st->{address}, $st->{target});
}

sub _format_thread_tag {
    my ($tag) = @_;
    return $tag unless defined $tag && length $tag;

    # Shorten recognized @@<id> tokens
    $tag =~ s/\@\@([0-9a-z]{26}|\$[0-9A-Za-z\-_\.]{43})/short_thread_id($1)/ge;

    # Ensure arrow indicator ↪ is present inside brackets
    $tag =~ s/^\[(?![->|↪])/\[↪/;

    # Colorize using the primary thread ID if tag is not already color-coded
    if ($tag !~ /\x03/ && $tag =~ /([0-9a-z]{1,26})/i) {
        my $col = thread_color($1);
        $tag = "${col}${tag}\x0f";
    }
    return $tag;
}

sub _compact_format_card {
    my ($lines) = @_;
    my ($main, @block_lines);
    foreach my $l (@$lines) {
        # Anchored prefix check prevents descriptions with '|' from matching
        if ($l =~ $BLOCK_PREFIX) {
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
        if ($m =~ s/$REPLY_QUOTE_RE//) {
            $reply_quote = $1 . $2 . $3;
        }

        # Extract replay timestamp ([YYYY-MM-DD HH:MM], [H:MM], or H:MM>)
        if ($m =~ s/^\s*($FMT_RE$TS_PAT$FMT_RE)\s*//) {
            $ts = $1;
        }

        # Preserve the full thread token for downstream handlers
        if ($m =~ s/^\s*($FMT_RE$TAG_PAT$FMT_RE)\s*//) {
            $tag = $1;
        }

        if ($m =~ s/\s*\((https?:\/\/[^\s()]+)\)\s*$//) {
            $pd_url = $1;
        }
        $m =~ s/^\s+|\s+$//g;
        $desc = $m;
    }

    # Extract prefix from the first block line when main line is unavailable or untagged
    if ((!length($ts) || !length($tag)) && @block_lines) {
        my $bl0 = $block_lines[0];
        $bl0 =~ s/$SPACE_RE/ /g;
        # Always strip block timestamp so subsequent tag extraction can match leading tag
        if ($bl0 =~ s/^\s*($FMT_RE$TS_PAT$FMT_RE)\s*//) {
            $ts = $1 unless length($ts);
        }
        if (!length($tag) && $bl0 =~ s/^\s*($FMT_RE$TAG_PAT$FMT_RE)\s*//) {
            $tag = $1;
        }
    }

    # Extract colored bar from the first block line (preserves red, yellow, green, or blue pipe/block)
    my $bar = "🮇 ";
    if (@block_lines && $block_lines[0] =~ /^\s*(?:$FMT_RE$TS_PAT$FMT_RE\s+)?(?:$FMT_RE$TAG_PAT$FMT_RE\s+)?($FMT_RE\s*(?:🮇|\||\xF0\x9F\xAE\x87)\s*(?:\x0f|\x03)?)/) {
        $bar = $1;
        $bar =~ s/^\s+|\s+$//g;
        $bar .= "\x0f" unless $bar =~ /\x0f$/;
        $bar .= " ";
    }

    # Only include timestamp and thread tag on bullets if the attachment block lines originally had them
    my ($block_ts, $block_tag) = ('', '');
    if (@block_lines) {
        my $bl0 = $block_lines[0];
        $bl0 =~ s/$SPACE_RE/ /g;
        if ($bl0 =~ s/^\s*($FMT_RE$TS_PAT$FMT_RE)\s*//) {
            $block_ts = $1;
        }
        if ($bl0 =~ s/^\s*($FMT_RE$TAG_PAT$FMT_RE)\s*//) {
            $block_tag = $1;
        }
    }

    # Filter block lines: OMIT table header, table row, and Actions title.
    #    KEEP everything else and seamlessly stitch wrapped continuation lines!
    my ($alert_id, $status, $assignee) = ('', '', '');
    my (@table_headers, @extra_fields);
    my $saw_table = 0;
    my $in_table_row = 0;
    my $in_actions = 0;
    my @kept_lines;

    foreach my $bl (@block_lines) {
        my $content = $bl;
        $content =~ s/$SPACE_RE/ /g;

        # Strip leading whitespace accepted by classifier before removing prefixes
        $content =~ s/^\s*//;
        $content =~ s/^$FMT_RE$TS_PAT$FMT_RE\s*//;
        $content =~ s/^$FMT_RE$TAG_PAT$FMT_RE\s*//;
        $content =~ s/^$FMT_RE(?:\xF0\x9F\xAE\x87|🮇|\|)$FMT_RE\s*//;
        $content =~ s/^\s+|\s+$//g;

        # Extract trailing thread reply quote (preserving IRC color codes) before table/link parsing
        if ($content =~ s/$REPLY_QUOTE_RE//) {
            $reply_quote = $1 . $2 . $3;
            $content =~ s/\s+$//;
        }
        next if $content eq '';

        my $clean = _clean_text($content);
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
                my %row;
                for my $i (0 .. $#table_headers) {
                    $row{$table_headers[$i]} = $parts[$i] if defined $parts[$i];
                }

                for my $k (keys %row) {
                    if ($k =~ /^Alert ID/i) {
                        my $aid = _clean_text($row{$k});
                        $aid =~ s/^\s+|\s+$//g;
                        $alert_id = length($aid) ? "\x02$aid\x02" : '';
                    } elsif ($k =~ /^Status/i) {
                        $status = $row{$k};
                        $status =~ s/^\s+|\s+$//g;
                    } elsif ($k =~ /^Assignee/i) {
                        my $asn = _clean_text($row{$k});
                        $asn =~ s/^\s+|\s+$//g;
                        $assignee = ($asn !~ /^(?:\@\s*)?\[unknown to me\]$/i) ? $asn : '';
                    }
                }

                # Preserve additional fields (e.g. Service)
                for my $h (@table_headers) {
                    if ($h !~ /^(?:Alert ID|Status|Assignee)/i && exists $row{$h} && length $row{$h}) {
                        my $val = _clean_text($row{$h});
                        $val =~ s/^\s+|\s+$//g;
                        push @extra_fields, "($val)" if length $val;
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
            if ($content =~ s/^(?:➥|\xE2\x9E\xA5|\xE2\x80\xA2|[-*])\s*/ ➥ /) {
                push @kept_lines, $content;
            } elsif (@kept_lines) {
                my $sep = (_clean_text($kept_lines[-1]) =~ $URL_SEP_PAT || $kept_lines[-1] =~ /\s\z/) ? '' : ' ';
                $kept_lines[-1] .= $sep . $content;
            } else {
                push @kept_lines, $content;
            }
        } else {
            # Outside Actions section: standardize bullets and stitch unfinished lines
            if ($content =~ s/^(?:➥|\xE2\x9E\xA5|\xE2\x80\xA2|[-*])\s*/➥ /) {
                push @kept_lines, $content;
            } elsif (@kept_lines && _is_line_open($kept_lines[-1])) {
                my $sep = (_clean_text($kept_lines[-1]) =~ $URL_SEP_PAT || $kept_lines[-1] =~ /\s\z/) ? '' : ' ';
                $kept_lines[-1] .= $sep . $content;
            } else {
                push @kept_lines, $content;
            }
        }
    }

    # Avoid re-compacting messages already formatted by a prior pass or another script
    if (!$saw_table) {
        my $clean_main = defined($main) ? _clean_text($main) : '';
        if ($clean_main =~ /\b$PD_ID_PAT\s+$STATUS_PAT/
            || $clean_main =~ /$STATUS_PAT\s+$PD_ID_PAT\b/
            || grep { _clean_text($_) =~ /(?:🮇|\|)\s*(?:➥|\xE2\x9E\xA5)\s*PagerDuty\s*\(/ } @block_lines) {
            return @$lines;
        }
    }

    # Restore status colors (and bold/italics) when not already color-coded
    if (length($status) && $status !~ /(?:\x03|\x04|\x1b\[)/) {
        my $clean_status = _clean_text($status);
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
        my $raw_aid = _clean_text($alert_id);
        $desc =~ s/^((?:[^\s:]+:\s+)?)$FMT_RE\Q$raw_aid\E$FMT_RE\s+$FMT_RE$STATUS_PAT$FMT_RE\s*/$1/;
        $desc =~ s/^($FMT_RE)Snoozed\s+/$1/i if $status =~ /\bSNOOZED\b/;
    }

    # Construct compact output matching historical templates
    my @out;
    my $first;
    my $lead = join(' ', grep { length($_) } ($ts, $tag, $alert_id, $status));

    if (length($assignee)) {
        (my $asn_nick = $assignee) =~ s/^\@//;
        if ($status =~ /\b(?:ACKNOWLEDGED|RESOLVED)\b/) {
            if ($status =~ /\bRESOLVED\b/ && $desc =~ /^(?:[^\s:]+:\s+)?${FMT_RE}Resolved\s+(?:by|through)\b/i) {
                $first = join(' ', grep { length($_) } ($lead, $desc, @extra_fields));
            } else {
                # Template: {id} {status} by {assignee} : {desc} [{extra}]
                $first = join(' ', grep { length($_) } ($lead, "by $assignee :", $desc, @extra_fields));
            }
        } elsif ($status =~ /\bSNOOZED\b/ && $desc =~ /^(?:[^\s:]+:\s+)?${FMT_RE}(?:Snoozed\s+)?by\s+\@?\Q$asn_nick\E\b/i) {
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
            if ($l =~ $ACTION_LINK_RE) {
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

my %COMPACT_ACTIVE_TID;

sub compact_timer_flush {
    my ($key) = @_;
    my $st = delete $COMPACT_BUFFER{$key} or return;
    Irssi::timeout_remove($st->{timer}) if defined $st->{timer};

    # Coordinate compact deadline: if an unfinished line belonging to this card is
    # still held by the rejoin timer, defer flush and let rejoining finish through
    # the normal handler.
    my $rejoin_key = ($st->{server}->{tag} // '') . '/' . lc($st->{target}) . '/' . lc($st->{nick});
    if (exists $REJOIN_BUFFER{$rejoin_key}
        && defined $REJOIN_BUFFER{$rejoin_key}->{compact_key}
        && $REJOIN_BUFFER{$rejoin_key}->{compact_key} eq $key) {
        my $ms = Irssi::settings_get_int('is_pd_bot_compact_timeout') || 500;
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
    return unless $server && defined($msg) && defined($nick) && defined($target) && chatnet_enabled($server);
    my $bot_nick = ($BOT_NICK //= Irssi::settings_get_str('is_pd_bot_nick'));

    # Accept bot nick in any channel, or scrollback nick in &messages
    return unless lc($nick) eq lc($bot_nick)
        || (lc($target) eq '&messages' && lc($nick) =~ m{^\Q$bot_nick\E/});

    # Include sender nick in the rejoin key to keep &messages streams separate
    my $key = ($server->{tag} // '') . '/' . lc($target) . '/' . lc($nick);

    # Core is-pd-bot incident caching (operates on complete lines)
    my $server_tag = $server->{tag};
    my $tid;

    # Line Healing (Rejoin split URLs and action bullets) - active in ALL bot channels
    if (Irssi::settings_get_bool('is_pd_bot_rejoin_urls') && !$REJOINING) {
        my $st = $REJOIN_BUFFER{$key};
        my $join_count = 1;
        my $latest_fragment = $msg;

        # If waiting on an open line and current message is not a new post/header, stitch them
        my $clean_prefix = _clean_text($msg);
        $clean_prefix =~ s/^\s*$TS_PAT\s*//;
        if ($st && $clean_prefix !~ $NEW_MSG_BOUNDARY) {
            Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
            my $cont_msg = $msg;
            $cont_msg =~ s/^\s*$FMT_RE$TS_PAT$FMT_RE\s*//;
            $msg = _join_messages($st->{msg}, $cont_msg);
            $join_count = ($st->{count} // 1) + 1;
            $latest_fragment = $cont_msg;
            delete $REJOIN_BUFFER{$key};

            unless ($join_count < 5 && _is_line_open($msg, $latest_fragment)) {
                local $REJOINING = 1;
                Irssi::signal_emit('message public', $server, $msg, $nick, $address, $target);
                Irssi::signal_stop();
                return;
            }
        } elsif ($st) {
            Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
            timer_rejoin_flush($key);
        }

        if (_is_line_open($msg, $latest_fragment)) {
            my $ms = Irssi::settings_get_int('is_pd_bot_rejoin_timeout') || 500;
            my $pending_compact_key;

            if (Irssi::settings_get_bool('is_pd_bot_compact_format')) {
                my $pagerduty_channel = get_pagerduty_channel();
                my $is_pd_chan       = (lc($target) eq lc($pagerduty_channel) && lc($nick) eq lc($bot_nick));
                my $is_messages_chan = (lc($target) eq '&messages' && lc($nick) eq lc("$bot_nick/$pagerduty_channel"));

                if ($is_pd_chan || $is_messages_chan) {
                    my $channel_key = ($server->{tag} // '') . '/' . lc($target) . '/' . lc($nick);
                    my $is_block = ($msg =~ $BLOCK_PREFIX) ? 1 : 0;
                    my $line_tid;

                    # Extract thread IDs only from leading tags after optional timestamp
                    my $leading = _clean_text($msg);
                    $leading =~ s/^\s*//;
                    $leading =~ s/^$TS_PAT\s*//;

                    if ($leading =~ /^\[(?:->|↪)?\@\@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/) {
                        $line_tid = $1;
                    } elsif ($leading =~ /^\[(?:->|↪)([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.|\]|,)/) {
                        $line_tid = $1;
                    } elsif ($leading =~ /^\[([0-9a-f]{3}|[0-9a-z]{26}|\$[0-9A-Za-z\-_\.]{1,43}|[0-9a-z]{1,25}(?:…|\.\.\.))\]/) {
                        $line_tid = $1;
                        $line_tid =~ s/(?:…|\.\.\.)$//;
                    }
                    $line_tid = resolve_thread_id($target, $line_tid) if $line_tid;

                    # Expand cached thread ID prefixes before computing rejoin keys
                    if ($line_tid && !is_canonical_tid($line_tid) && exists $THREAD_PD_MAP{$server_tag}
                        && !exists $THREAD_PD_MAP{$server_tag}{$line_tid}) {
                        my @matches = grep {
                            is_canonical_tid($_) && index($_, $line_tid) == 0
                        } keys %{$THREAD_PD_MAP{$server_tag}};
                        $line_tid = $matches[0] if @matches == 1;
                    }

                    if ($is_block) {
                        $line_tid //= $COMPACT_ACTIVE_TID{$channel_key};
                    }
                    $pending_compact_key = $channel_key . '/' . ($line_tid // 'notid');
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
    my $pagerduty_channel = get_pagerduty_channel();
    my $is_pd_chan       = (lc($target) eq lc($pagerduty_channel) && lc($nick) eq lc($bot_nick));
    my $is_messages_chan = (lc($target) eq '&messages' && lc($nick) eq lc("$bot_nick/$pagerduty_channel"));
    return unless ($is_pd_chan || $is_messages_chan);

    my $status_pattern = $STATUS_PAT;

    my $clean_msg = $msg;
    $clean_msg =~ s/\x03(?:\d{1,2}(?:,\d{1,2})?)?//g;
    $clean_msg =~ s/\x04(?:[0-9a-fA-F]{6}(?:,[0-9a-fA-F]{6})?)?//g;
    $clean_msg =~ s/[\x02\x0f\x11\x16\x1d\x1e\x1f]//g;
    $clean_msg =~ s/$SPACE_RE/ /g;
    my $bot_quote = qr/\Q${bot_nick}\E(?:\/\Q${pagerduty_channel}\E)?/;
    $clean_msg =~ s/\(re (?>[^()]|(?<paren>\((?>[^()]|(?&paren))*\)))*?\@$bot_quote: (?>[^()]|(?&paren))*\)//g;
    $clean_msg =~ s/\(re [^)]*?\@$bot_quote: .*?\)//g;

    # Extract thread ID only from leading tag after optional timestamp
    my $leading_tag_msg = $clean_msg;
    $leading_tag_msg =~ s/^\s*//;
    $leading_tag_msg =~ s/^$TS_PAT\s*//;

    if ($leading_tag_msg =~ /^\[(?:->|↪)?\@\@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/) {
        $tid = $1;
    } elsif ($leading_tag_msg =~ /^\[(?:->|↪)([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.|\]|,)/) {
        $tid = $1;
    } elsif ($leading_tag_msg =~ /^\[([0-9a-f]{3}|[0-9a-z]{26}|\$[0-9A-Za-z\-_\.]{1,43}|[0-9a-z]{1,25}(?:…|\.\.\.))\]/) {
        $tid = $1;
        $tid =~ s/(?:…|\.\.\.)$//;
    }
    $tid = resolve_thread_id($target, $tid) if $tid;
    # Explicit prefixes can outlive pending continuations; only expand a unique full ID.
    if ($tid && !is_canonical_tid($tid) && exists $THREAD_PD_MAP{$server_tag}
        && !exists $THREAD_PD_MAP{$server_tag}{$tid}) {
        my @matches = grep {
            is_canonical_tid($_) && index($_, $tid) == 0
        } keys %{$THREAD_PD_MAP{$server_tag}};
        $tid = $matches[0] if @matches == 1;
    }
    my $explicit_tid = $tid;
    my $message_content = $clean_msg;

    # Strip all supported replay timestamp forms before cache parsing
    $message_content =~ s/^$TS_PAT\s*//;
    if ($explicit_tid) {
        $message_content =~ s/^\[(?:->|↪)?(?:\@\@)?(?:[0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})(?:…|\.\.\.)?(?:,[^\]]+)?\]\s*//;
    }

    # Prevent historical replay from modifying the live incident cache
    my $is_replay = ($is_messages_chan || $clean_msg =~ /^\s*$TS_PAT/);

    if ($is_pd_chan && !$is_replay) {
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

        my ($url_pd_id) = $clean_msg =~ m{incidents/((?:P[A-Z0-9]{6}|Q[A-Z0-9]{13}))\b};
        my ($table_pd_id) = $message_content =~ /\A(?:🮇|\|)\s*((?:P[A-Z0-9]{6}|Q[A-Z0-9]{13}))\b/;
        my ($status_pd_id, $raw_status) = $message_content =~ /((?:P[A-Z0-9]{6}|Q[A-Z0-9]{13}))\s+.*?($status_pattern)/;
        my ($message_status) = $message_content =~ /($status_pattern)/;
        my $thread_pd_id;
        $thread_pd_id = $1 if $explicit_tid
            && $message_content =~ /\A((?:P[A-Z0-9]{6}|Q[A-Z0-9]{13}))\b/;
        my $recognized_pd_id = $status_pd_id || $table_pd_id || $url_pd_id || $thread_pd_id;
        my $has_pd_id = defined $recognized_pd_id;
        my $has_status = defined $message_status;
        my $has_table_marker = $message_content =~ /\A(?:🮇|\|)/;
        my $same_thread = $explicit_tid && $PENDING_TID{$server_tag}
            && is_thread_alias($server_tag, $explicit_tid, $PENDING_TID{$server_tag});
        if ($PENDING_PD_ID{$server_tag} && !$has_pd_id
            && !$has_table_marker && !$same_thread) {
            $PENDING_PD_ID{$server_tag} = undef;
            $PENDING_TID{$server_tag} = undef;
            delete $PENDING_SINCE{$server_tag};
        }

        # Track pending incident ID from a URL, table row, or status-bearing line
        if ($recognized_pd_id && $clean_msg !~ /Alert ID/) {
            if ($PENDING_PD_ID{$server_tag} && $PENDING_PD_ID{$server_tag} ne $recognized_pd_id) {
                $tid = $PENDING_TID{$server_tag} = undef unless $explicit_tid;
                delete $PENDING_SINCE{$server_tag};
            }
            $PENDING_PD_ID{$server_tag} = $recognized_pd_id;
            set_thread_pd_map($server_tag, $tid, $PENDING_PD_ID{$server_tag});
        }

        # Clean up resolved PagerDuty incident from cache (same-line or wrapped table)
        if (($status_pd_id && $raw_status =~ /✅ RESOLVED/) || ($PENDING_PD_ID{$server_tag} && $clean_msg =~ /✅ RESOLVED/)) {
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
        elsif ($status_pd_id && $raw_status !~ /✅ RESOLVED/) {
            $pd_id = $status_pd_id;
            $PD_STATUS{$server_tag}{$pd_id} = ($raw_status =~ /UNACKNOWLEDGED/) ? '‼️ UNACKNOWLEDGED' : $raw_status;
            set_thread_pd_map($server_tag, $tid, $pd_id);
            $PENDING_PD_ID{$server_tag} = undef;
            $PENDING_TID{$server_tag}   = undef;
        }
        elsif ($PENDING_PD_ID{$server_tag} && $message_status && $message_status !~ /✅ RESOLVED/) {
            $pd_id = $PENDING_PD_ID{$server_tag};
            $raw_status = $message_status;
            $PD_STATUS{$server_tag}{$pd_id} = ($raw_status =~ /UNACKNOWLEDGED/) ? '‼️ UNACKNOWLEDGED' : $raw_status;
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
            if (scalar(@$cache) > get_pagerduty_cache_size()) {
                my $popped = pop(@$cache);
                if ($popped && !is_pd_id_mapped($server_tag, $popped)) {
                    delete $PD_STATUS{$server_tag}{$popped};
                }
            }
        }
    }

    # Presentation Layer (Buffer card if compact format enabled)
    if (Irssi::settings_get_bool('is_pd_bot_compact_format')) {
        # Avoid re-buffering output already compacted by is-pd-bot-compact.pl (status before ID);
        # ID-before-status lines (e.g. say_incident_rs_status) stay buffered so table blocks remain attached.
        my $is_already_compacted = ($clean_msg !~ /^\s*(?:$TS_PAT\s+)?(?:$TAG_PAT\s+)?(?:🮇|\||\xF0\x9F\xAE\x87)/
            && $clean_msg =~ /$STATUS_PAT\s+$PD_ID_PAT\b/) ? 1 : 0;
        return if $is_already_compacted;

        # Check block prefix at the valid anchor position
        my $is_block = ($msg =~ $BLOCK_PREFIX) ? 1 : 0;

        # Track card thread independently of cache state so subsequent lines keep their thread
        my $channel_key = ($server->{tag} // '') . '/' . lc($target) . '/' . lc($nick);
        if ($is_block) {
            $tid //= $COMPACT_ACTIVE_TID{$channel_key};
        }

        my $compact_key = $channel_key . '/' . ($tid // 'notid');
        my $st = $COMPACT_BUFFER{$compact_key};

        if ($st && $is_block) {
            # Bound buffer to prevent unbounded memory growth
            if (@{$st->{lines}} < 50) {
                push @{$st->{lines}}, $msg;
            } else {
                compact_timer_flush($compact_key);
                return;
            }
        } else {
            compact_timer_flush($compact_key) if $st;
            # Install replacement state after flushing the old card
            $COMPACT_ACTIVE_TID{$channel_key} = $tid unless $is_block;

            $COMPACT_BUFFER{$compact_key} = {
                server      => $server,
                nick        => $nick,
                address     => $address,
                target      => $target,
                channel_key => $channel_key,
                tid         => $tid,
                lines       => [$msg],
            };
        }

        Irssi::timeout_remove($COMPACT_BUFFER{$compact_key}->{timer}) if defined $COMPACT_BUFFER{$compact_key}->{timer};
        my $ms = Irssi::settings_get_int('is_pd_bot_compact_timeout') || 500;
        $COMPACT_BUFFER{$compact_key}->{timer} = Irssi::timeout_add_once($ms, 'compact_timer_flush', $compact_key);

        Irssi::signal_stop();
        return;
    }
}
Irssi::signal_add_first('message public', 'signal_message_public');

Irssi::signal_add('server disconnected', sub {
    my ($server) = @_;
    return unless $server && defined $server->{tag};
    my $pfx = $server->{tag} . '/';
    # Cancel pending rejoin timers before flushing
    for my $k (grep { index($_, $pfx) == 0 } keys %REJOIN_BUFFER) {
        my $st = delete $REJOIN_BUFFER{$k};
        if ($st) {
            Irssi::timeout_remove($st->{timer}) if defined $st->{timer};
            local $REJOINING = 1;
            Irssi::signal_emit('message public', $st->{server}, $st->{msg}, $st->{nick}, $st->{address}, $st->{target});
        }
    }
    # Cancel pending compact timers before flushing
    for my $k (grep { index($_, $pfx) == 0 } keys %COMPACT_BUFFER) {
        my $st = $COMPACT_BUFFER{$k};
        Irssi::timeout_remove($st->{timer}) if $st && defined $st->{timer};
        compact_timer_flush($k);
    }
});

# Tab auto-completion for PagerDuty incident IDs in cache
sub signal_complete_word_pagerduty {
    my ($complist, $window, $word, $linestart, $want_space) = @_;

    return unless $window && chatnet_enabled($window->{active_server});
    return unless $window->{active};
    my $server_tag = $window->{active_server}->{tag};

    my $pagerduty_channel = get_pagerduty_channel();
    return unless (lc($window->{active}->{name}) eq lc($pagerduty_channel)
                   || lc($window->{active}->{name}) eq '&messages'
                   || $window->{active}->{name} =~ /^@@/);

    return unless $word =~ /^[PQ]/i;

    my %seen;
    # Prioritize thread-mapped incident if replying in a thread context
    my $thread_id;
    if ($linestart && $linestart =~ /^@@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/i) {
        $thread_id = $1;
    } elsif ($window->{active}->{name} =~ /^@@([0-9a-z]{1,26}|\$[0-9A-Za-z\-_\.]{1,43})/i) {
        $thread_id = $1;
    }

    if ($thread_id) {
        my $channel = (lc($window->{active}->{name}) eq lc($pagerduty_channel)) ? $window->{active}->{name} : $pagerduty_channel;
        my $target_tid = resolve_thread_id($channel, $thread_id);
        my $mapped_id = find_thread_pd_id($server_tag, $target_tid);
        if ($mapped_id && index(uc($mapped_id), uc($word)) == 0) {
            push(@$complist, $mapped_id);
            $seen{$mapped_id} = 1;
        }
    }

    foreach my $pd_id (@{$PD_CACHE{$server_tag} // []}) {
        next if $seen{$pd_id}++;
        push(@$complist, $pd_id) if index(uc($pd_id), uc($word)) == 0;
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
