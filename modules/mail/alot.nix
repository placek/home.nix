{ config
, lib
, pkgs
, ...
}:
let
  excludes = "not tag:spam and not tag:killed";
  defaultSearch = "search tag:unread and ${excludes}";
  accountSearch = identity: "search tag:account:${identity} and ${excludes}";

  # mail.accounts.<identity>.key jumps to that account. ',' leads, since the
  # bare letters are taken per-mode: search binds a/s to toggletags, thread
  # binds f to forward.
  accountBindings = lib.mapAttrs'
    (identity: value: lib.nameValuePair "'g ${value.key}'" (accountSearch identity))
    config.mail.accounts;

  accountKeys = lib.mapAttrsToList (_: value: value.key) config.mail.accounts;
in
{
  config = {
    assertions = [{
      assertion = lib.length (lib.unique accountKeys) == lib.length accountKeys;
      message = "mail.accounts: duplicate key values ${toString accountKeys}, each account needs a distinct one.";
    }];

    programs.alot.enable = true;

    programs.alot.settings.initial_command = defaultSearch;
    programs.alot.settings.handle_mouse = true;
    programs.alot.settings.prefer_plaintext = true;
    programs.alot.settings.attachment_prefix = "${config.home.homeDirectory}/Downloads/";
    programs.alot.settings.thread_statusbar = "[{buffer_no}: thread] {subject}, {input_queue} messages: {message_count}";
    programs.alot.settings.quit_on_last_bclose = true;

    programs.alot.bindings.global = {
      "q" = "bclose; refresh;";
      "d" = "";
      "\\" = "";
      "|" = "";
      "U" = "";
      "esc" = "bufferlist";
      "I" = defaultSearch;
      "t" = "taglist";
    } // accountBindings;

    programs.alot.bindings.search = {
      "&" = "";
      "l" = "";
      "O" = "";
      "/" = "refineprompt";
      "enter" = "select; fold *; untag unread;";
    };

    home.file.mailcap = {
      enable = true;
      target = ".mailcap";
      text = ''
        text/html; ${pkgs.w3m}/bin/w3m -dump -o document_charset=%{charset} -o display_link_number=1 '%s'; nametemplate=%s.html; copiousoutput
      '';
    };
  };
}
