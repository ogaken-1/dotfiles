{
  programs.lazygit = {
    enable = true;
    settings = {
      gui = {
        timeFormat = "2006-01-02";
      };
      git = {
        parseEmoji = true;
        autoFetch = false;
      };
    };
  };
}
