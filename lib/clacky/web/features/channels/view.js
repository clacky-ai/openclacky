// ── Channels · view — platform metadata + rendering + DOM wiring ───────────
//
// Owns PLATFORM_META (logos/labels), all card rendering, and event wiring.
// Reads data through ChannelsStore.state and reacts to store events. Toggle /
// test / setup go through store actions.
//
// Augments the `Channels` facade with onPanelShow.
//
// Depends on: ChannelsStore, I18n, global $ helper.
// ───────────────────────────────────────────────────────────────────────────

const ChannelsView = (() => {

  function PLATFORM_META() {
    return {
      feishu: {
        logo:      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="62.16 94.5 407.87 324.19" aria-hidden="true"><path d="M274.18 264.785q.515-.517 1.03-1.027c.685-.688 1.372-1.258 2.056-1.945l1.37-1.372 4.118-4.113 5.598-5.601 4.8-4.797 4.575-4.457 4.796-4.688 4.344-4.344 6.059-6.054c1.14-1.145 2.285-2.29 3.543-3.317 2.168-2.054 4.457-4 6.855-5.828 2.172-1.715 4.344-3.312 6.516-4.914 3.082-2.172 6.398-4.344 9.71-6.285 3.204-1.941 6.63-3.656 10.06-5.371 3.199-1.602 6.515-2.973 9.827-4.23 1.829-.684 3.774-1.372 5.602-2.055.914-.344 1.941-.688 2.856-.914-8.57-33.715-24.227-64.575-45.258-90.86-4.114-5.14-10.399-8.113-17.028-8.113H130.754c-3.203 0-4.457 4-1.945 5.941 59.543 43.66 109.144 99.887 145.03 164.801 0-.226.227-.34.34-.457m0 0" fill="#00d6b9"/><path d="M204.79 418.691c90.288 0 169.03-49.828 210.058-123.543 1.488-2.628 2.859-5.257 4.23-7.882q-3.087 6-6.86 11.312l-2.741 3.77c-1.141 1.488-2.399 2.972-3.657 4.457-1.03 1.144-2.058 2.285-3.086 3.316-2.058 2.172-4.343 4.227-6.629 6.172a53 53 0 0 1-3.886 3.2c-1.598 1.144-3.086 2.284-4.684 3.429-1.031.683-2.058 1.371-3.086 1.941-1.144.684-2.172 1.258-3.316 1.942a131 131 0 0 1-6.969 3.543c-2.059.918-4.117 1.828-6.289 2.515-2.285.801-4.57 1.602-6.969 2.285-3.543.914-7.086 1.715-10.742 2.286-2.629.457-5.258.687-8 .914-2.86.23-5.601.23-8.457.23-3.086 0-6.289-.23-9.488-.57a83 83 0 0 1-7.086-1.031c-2.055-.34-4.113-.801-6.168-1.258-1.031-.227-2.176-.57-3.203-.797-2.973-.8-6.055-1.602-9.028-2.516-1.488-.457-2.972-.914-4.457-1.258-2.172-.683-4.457-1.37-6.629-2.058-1.828-.57-3.656-1.14-5.37-1.711q-2.573-.86-5.145-1.715c-1.14-.344-2.285-.8-3.543-1.144-1.371-.457-2.856-1.028-4.227-1.485-1.027-.344-2.058-.687-2.972-1.027-1.942-.688-4-1.488-5.942-2.172-1.144-.457-2.285-.914-3.43-1.258-1.484-.57-3.085-1.144-4.57-1.828-1.601-.687-3.203-1.258-4.8-1.945-1.028-.457-2.06-.797-3.087-1.258-1.257-.57-2.628-1.027-3.886-1.598-1.028-.457-1.942-.8-2.969-1.258l-3.086-1.37c-.914-.344-1.832-.801-2.746-1.145a44 44 0 0 1-2.512-1.14c-.8-.345-1.715-.802-2.515-1.145-.914-.344-1.715-.801-2.512-1.141-1.031-.457-2.172-1.031-3.203-1.484-1.14-.575-2.285-1.032-3.426-1.602-1.258-.574-2.402-1.144-3.66-1.715-1.027-.457-2.055-1.027-3.082-1.484-54.172-26.973-102.172-63.086-143.09-106.746-2.055-2.172-5.71-.684-5.71 2.289l.112 154.398v12.57c0 7.317 3.543 14.06 9.598 18.172 38.172 24.801 83.773 39.543 132.914 39.543m0 0" fill="#3370ff"/><path d="M414.84 295.188c0 .113-.113.113-.113.226zl.8-1.489c-.343.457-.574 1.028-.8 1.488m3.793-7.05.226-.457.114-.23q-.17.513-.34.687m0 0" fill="#133c9a"/><path d="M470.035 201.121c-18.285-9.031-38.86-14.059-60.687-14.059-12.914 0-25.485 1.829-37.371 5.141-1.372.344-2.743.8-4.114 1.258-.914.344-1.941.574-2.855.914-1.945.688-3.774 1.375-5.602 2.059-3.316 1.257-6.629 2.742-9.828 4.23-3.43 1.598-6.742 3.426-10.058 5.371a128 128 0 0 0-9.715 6.285c-2.285 1.602-4.457 3.2-6.512 4.914a154 154 0 0 0-6.86 5.828c-1.14 1.141-2.398 2.172-3.542 3.313l-6.055 6.059-4.344 4.343-4.8 4.684-4.57 4.46-4.802 4.798-11.086 11.086c-.687.687-1.37 1.37-2.058 1.945l-1.028 1.027c-.457.457-1.027 1.028-1.601 1.485-.57.57-1.14 1.031-1.711 1.601a244.4 244.4 0 0 1-49.828 35.313c1.027.457 2.168 1.027 3.199 1.488.8.34 1.715.797 2.512 1.14.8.344 1.715.801 2.515 1.145.801.344 1.602.684 2.516 1.14.914.345 1.828.802 2.742 1.145l3.086 1.371c1.027.457 1.942.801 2.969 1.258 1.258.57 2.629 1.028 3.887 1.598 1.03.46 2.058.8 3.086 1.258 1.601.687 3.199 1.258 4.8 1.945 1.485.57 3.086 1.14 4.57 1.828 1.145.457 2.286.914 3.43 1.258 1.946.684 4 1.484 5.946 2.172a81 81 0 0 1 2.968 1.027c1.371.457 2.856 1.028 4.23 1.485 1.141.343 2.286.8 3.544 1.14q2.567.86 5.14 1.719c1.829.57 3.657 1.14 5.372 1.71 2.171.688 4.457 1.376 6.628 2.06 1.489.457 2.973.914 4.457 1.257 2.973.914 5.942 1.715 9.032 2.512 1.027.344 2.168.574 3.199.8 2.055.458 4.113.915 6.172 1.259 2.398.457 4.683.8 7.082 1.03 3.203.34 6.402.571 9.488.571 2.856 0 5.715 0 8.457-.23 2.63-.227 5.371-.457 8-.914 3.656-.57 7.2-1.371 10.742-2.286 2.399-.683 4.688-1.37 6.973-2.285 2.172-.8 4.227-1.601 6.285-2.515 2.399-1.028 4.684-2.285 6.973-3.543 1.14-.57 2.168-1.258 3.312-1.942 1.028-.687 2.059-1.257 3.086-1.945 1.602-1.027 3.2-2.168 4.684-3.426a52 52 0 0 0 3.887-3.203c2.289-1.941 4.457-4 6.628-6.168 1.032-1.031 2.06-2.172 3.086-3.316 1.258-1.485 2.516-2.969 3.657-4.457.918-1.258 1.828-2.512 2.742-3.77 2.515-3.543 4.8-7.316 6.86-11.199l2.284-4.688 21.145-42.171v.113c6.742-14.742 16.226-28.113 27.656-39.426m0 0" fill="#133c9a"/></svg>`,
        logoClass: "channel-logo-feishu",
        name:      I18n.t("channels.feishu.name"),
        desc:      I18n.t("channels.feishu.desc"),
        setupCmd:  "/channel-manager setup feishu",
        testCmd:   "/channel-manager doctor",
      },
      wecom: {
        logo:      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" aria-hidden="true"><path fill="#fff" d="m17.326 8.158l-.003-.007a6.6 6.6 0 0 0-1.178-1.674c-1.266-1.307-3.067-2.19-5.102-2.417a9.3 9.3 0 0 0-2.124 0h-.001c-2.061.228-3.882 1.107-5.14 2.405a6.7 6.7 0 0 0-1.194 1.682A5.7 5.7 0 0 0 2 10.657c0 1.106.332 2.218.988 3.201l.006.01c.391.594 1.092 1.39 1.637 1.83l.983.793l-.208.875l.527-.267l.708-.358l.761.225c.467.137.955.227 1.517.29h.005q.515.06 1.026.059c.355 0 .724-.02 1.095-.06a9 9 0 0 0 1.346-.258c.095.7.43 1.337.932 1.81c-.658.208-1.352.358-2.061.436c-.442.048-.883.072-1.312.072q-.627 0-1.253-.072a10.7 10.7 0 0 1-1.861-.36l-2.84 1.438s-.29.131-.44.131c-.418 0-.702-.285-.702-.704c0-.252.067-.598.128-.84l.394-1.653c-.728-.586-1.563-1.544-2.052-2.287A7.76 7.76 0 0 1 0 10.658a7.7 7.7 0 0 1 .787-3.39a8.7 8.7 0 0 1 1.551-2.19c1.61-1.665 3.878-2.73 6.359-3.006a11.3 11.3 0 0 1 2.565 0c2.47.275 4.712 1.353 6.323 3.017a8.6 8.6 0 0 1 1.539 2.192c.466.945.769 1.937.769 2.978a3.06 3.06 0 0 0-2-.005c-.001-.644-.189-1.329-.564-2.09zm4.125 6.977l-.024-.024l-.024-.018l-.024-.018l-.096-.095a4.24 4.24 0 0 1-1.169-2.192q0-.038-.006-.075l-.006-.056l-.035-.144a1.3 1.3 0 0 0-.358-.61a1.386 1.386 0 0 0-1.957 0a1.4 1.4 0 0 0 0 1.963c.191.191.418.311.668.371c.024.012.06.012.084.012q.019 0 .041.006q.023.005.042.006a4.24 4.24 0 0 1 2.231 1.186c.048.048.096.095.131.143a.323.323 0 0 0 .466 0a.35.35 0 0 0 .036-.455m-1.05 4.37l-.025.025c-.119.096-.31.096-.453-.036a.326.326 0 0 1 0-.467c.047-.036.094-.083.141-.13l.002-.002a4.27 4.27 0 0 0 1.187-2.28q.005-.024.006-.043c0-.024 0-.06.012-.084a1.386 1.386 0 0 1 2.326-.67a1.4 1.4 0 0 1 0 1.964c-.167.18-.382.299-.608.359l-.143.036l-.057.005q-.035.006-.075.007a4.2 4.2 0 0 0-2.183 1.173l-.095.096q-.009.01-.018.024t-.018.024m-4.392-1.053l.024.024l.024.018q.015.009.024.018l.096.096a4.25 4.25 0 0 1 1.169 2.19q0 .04.006.076q.005.03.006.057l.035.143c.06.228.18.443.358.611c.537.539 1.42.539 1.957 0a1.4 1.4 0 0 0 0-1.964a1.4 1.4 0 0 0-.668-.371c-.024-.012-.06-.012-.084-.012q-.018 0-.041-.006l-.042-.006a4.25 4.25 0 0 1-2.231-1.185a1.4 1.4 0 0 1-.131-.144a.323.323 0 0 0-.466 0a.325.325 0 0 0-.036.455m1.039-4.358l.024-.024a.32.32 0 0 1 .453.035a.326.326 0 0 1 0 .467c-.047.036-.094.083-.141.13l-.002.002a4.27 4.27 0 0 0-1.187 2.281l-.006.042c0 .024 0 .06-.012.084a1.386 1.386 0 0 1-2.326.67a1.4 1.4 0 0 1 0-1.963c.166-.18.381-.3.608-.36l.143-.035q.026 0 .056-.006q.037-.005.075-.006a4.2 4.2 0 0 0 2.183-1.174l.096-.095l.018-.025z"/></svg>`,
        logoClass: "channel-logo-wecom",
        name:      I18n.t("channels.wecom.name"),
        desc:      I18n.t("channels.wecom.desc"),
        setupCmd:  "/channel-manager setup wecom",
        testCmd:   "/channel-manager doctor",
      },
      weixin: {
        logo:      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" aria-hidden="true"><path fill="#fff" d="M8.796 17.027H8.75c-1.153 0-2.254-.188-3.262-.53L2.65 17.92l.352-2.712C1.162 13.855 0 11.861 0 9.64c0-4.083 3.918-7.39 8.75-7.39c4.174 0 7.665 2.468 8.54 5.77a9 9 0 0 0-.6-.02c-4.364 0-8.19 3.037-8.19 7.11c0 .67.104 1.312.296 1.917M6 8a1 1 0 1 0 0-2a1 1 0 0 0 0 2m5.5.007a1 1 0 1 0 0-2a1 1 0 0 0 0 2"/><path fill="#fff" d="M21.874 19.52C23.187 18.405 24 16.863 24 15.16C24 11.758 20.754 9 16.75 9S9.5 11.758 9.5 15.161s3.246 6.161 7.25 6.161c.95 0 1.856-.155 2.686-.437l2.438 1.407zm-7.564-5.362a1 1 0 1 1 0-2a1 1 0 0 1 0 2m4.88 0a1 1 0 1 1 0-2a1 1 0 0 1 0 2"/></svg>`,
        logoClass: "channel-logo-weixin",
        name:      I18n.t("channels.weixin.name"),
        desc:      I18n.t("channels.weixin.desc"),
        setupCmd:  "/channel-manager setup weixin",
        testCmd:   "/channel-manager doctor",
      },
      dingtalk: {
        logo:      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" aria-hidden="true"><path fill="#fff" d="M573.7 252.5C422.5 197.4 201.3 96.7 201.3 96.7c-15.7-4.1-17.9 11.1-17.9 11.1c-5 61.1 33.6 160.5 53.6 182.8c19.9 22.3 319.1 113.7 319.1 113.7S326 357.9 270.5 341.9c-55.6-16-37.9 17.8-37.9 17.8c11.4 61.7 64.9 131.8 107.2 138.4c42.2 6.6 220.1 4 220.1 4s-35.5 4.1-93.2 11.9c-42.7 5.8-97 12.5-111.1 17.8c-33.1 12.5 24 62.6 24 62.6c84.7 76.8 129.7 50.5 129.7 50.5c33.3-10.7 61.4-18.5 85.2-24.2L565 743.1h84.6L603 928l205.3-271.9H700.8l22.3-38.7c.3.5.4.8.4.8S799.8 496.1 829 433.8l.6-1h-.1c5-10.8 8.6-19.7 10-25.8c17-71.3-114.5-99.4-265.8-154.5"/></svg>`,
        logoClass: "channel-logo-dingtalk",
        name:      I18n.t("channels.dingtalk.name"),
        desc:      I18n.t("channels.dingtalk.desc"),
        setupCmd:  "/channel-manager setup dingtalk",
        testCmd:   "/channel-manager doctor",
      },
      discord: {
        logo:      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" aria-hidden="true"><path fill="#fff" d="M20.317 4.3698a19.7913 19.7913 0 00-4.8851-1.5152.0741.0741 0 00-.0785.0371c-.211.3753-.4447.8648-.6083 1.2495-1.8447-.2762-3.68-.2762-5.4868 0-.1636-.3933-.4058-.8742-.6177-1.2495a.077.077 0 00-.0785-.037 19.7363 19.7363 0 00-4.8852 1.515.0699.0699 0 00-.0321.0277C.5334 9.0458-.319 13.5799.0992 18.0578a.0824.0824 0 00.0312.0561c2.0528 1.5076 4.0413 2.4228 5.9929 3.0294a.0777.0777 0 00.0842-.0276c.4616-.6304.8731-1.2952 1.226-1.9942a.076.076 0 00-.0416-.1057c-.6528-.2476-1.2743-.5495-1.8722-.8923a.077.077 0 01-.0076-.1277c.1258-.0943.2517-.1923.3718-.2914a.0743.0743 0 01.0776-.0105c3.9278 1.7933 8.18 1.7933 12.0614 0a.0739.0739 0 01.0785.0095c.1202.099.246.1981.3728.2924a.077.077 0 01-.0066.1276 12.2986 12.2986 0 01-1.873.8914.0766.0766 0 00-.0407.1067c.3604.698.7719 1.3628 1.225 1.9932a.076.076 0 00.0842.0286c1.961-.6067 3.9495-1.5219 6.0023-3.0294a.077.077 0 00.0313-.0552c.5004-5.177-.8382-9.6739-3.5485-13.6604a.061.061 0 00-.0312-.0286zM8.02 15.3312c-1.1825 0-2.1569-1.0857-2.1569-2.419 0-1.3332.9555-2.4189 2.157-2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332-.9555 2.4189-2.1569 2.4189zm7.9748 0c-1.1825 0-2.1569-1.0857-2.1569-2.419 0-1.3332.9554-2.4189 2.1569-2.4189 1.2108 0 2.1757 1.0952 2.1568 2.419 0 1.3332-.946 2.4189-2.1568 2.4189Z"/></svg>`,
        logoClass: "channel-logo-discord",
        name:      I18n.t("channels.discord.name"),
        desc:      I18n.t("channels.discord.desc"),
        setupCmd:  "/channel-manager setup discord",
        testCmd:   "/channel-manager doctor",
      },
      telegram: {
        logo:      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" aria-hidden="true"><path fill="#fff" d="M11.944 0A12 12 0 0 0 0 12a12 12 0 0 0 12 12 12 12 0 0 0 12-12A12 12 0 0 0 12 0a12 12 0 0 0-.056 0zm4.962 7.224c.1-.002.321.023.465.14a.506.506 0 0 1 .171.325c.016.093.036.306.02.472-.18 1.898-.962 6.502-1.36 8.627-.168.9-.499 1.201-.82 1.23-.696.065-1.225-.46-1.9-.902-1.056-.693-1.653-1.124-2.678-1.8-1.185-.78-.417-1.21.258-1.91.177-.184 3.247-2.977 3.307-3.23.007-.032.014-.15-.056-.212s-.174-.041-.249-.024c-.106.024-1.793 1.14-5.061 3.345-.48.33-.913.49-1.302.48-.428-.008-1.252-.241-1.865-.44-.752-.245-1.349-.374-1.297-.789.027-.216.325-.437.893-.663 3.498-1.524 5.83-2.529 6.998-3.014 3.332-1.386 4.025-1.627 4.476-1.635z"/></svg>`,
        logoClass: "channel-logo-telegram",
        name:      I18n.t("channels.telegram.name"),
        desc:      I18n.t("channels.telegram.desc"),
        setupCmd:  "/channel-manager setup telegram",
        testCmd:   "/channel-manager doctor",
      },
      qq: {
        logo:      `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 448 512" aria-hidden="true"><path fill="#fff" d="M434.1 420.4c-11.5 1.4-44.9-52.7-44.9-52.7 0 31.3-16.1 72.2-51 101.8 16.8 5.2 54.8 19.2 45.8 34.4-7.3 12.3-125.5 7.9-159.6 4-34.1 3.8-152.3 8.3-159.6-4-9-15.2 28.9-29.2 45.8-34.4-34.9-29.5-51.1-70.4-51.1-101.8 0 0-33.3 54.1-44.9 52.7-5.4-.6-12.4-29.6 9.3-99.7 10.3-33 22-60.5 40.1-105.8-3.1-116.9 45.2-215 160.3-215 113.7 0 163.2 96.1 160.3 215 18.1 45.2 29.9 72.9 40.1 105.8 21.8 70.1 14.7 99.1 9.3 99.7z"/></svg>`,
        logoClass: "channel-logo-qq",
        name:      I18n.t("channels.qq.name"),
        desc:      I18n.t("channels.qq.desc"),
        setupCmd:  "/channel-manager setup qq",
        testCmd:   "/channel-manager doctor",
      },
    };
  }

  const MORE_SVG = '<svg width="16" height="16" viewBox="0 0 24 24" fill="currentColor" xmlns="http://www.w3.org/2000/svg"><circle cx="5" cy="12" r="1.7"/><circle cx="12" cy="12" r="1.7"/><circle cx="19" cy="12" r="1.7"/></svg>';
  const PLUS_SVG = '<svg width="16" height="16" viewBox="0 0 24 24" fill="none" xmlns="http://www.w3.org/2000/svg"><path d="M12 5.5v13M5.5 12h13" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"/></svg>';
  const MENU_ICONS = {
    test:  '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M22 11.08V12a10 10 0 1 1-5.93-9.14"/><polyline points="22 4 12 14.01 9 11.01"/></svg>',
    setup: '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 15a2 2 0 0 1-2 2H7l-4 4V5a2 2 0 0 1 2-2h14a2 2 0 0 1 2 2z"/></svg>',
    add:   '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="9"/><path d="M8 12h8M12 8v8"/></svg>',
    rename: '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 20h9"/><path d="M16.5 3.5a2.12 2.12 0 0 1 3 3L7 19l-4 1 1-4z"/></svg>',
    blocklist: '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M16 21v-2a4 4 0 0 0-4-4H5a4 4 0 0 0-4 4v2"/><circle cx="8.5" cy="7" r="4"/><line x1="18" y1="8" x2="23" y2="13"/><line x1="23" y1="8" x2="18" y2="13"/></svg>',
    delete: '<svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="3 6 5 6 21 6"/><path d="M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6"/><path d="M10 11v6M14 11v6"/><path d="M9 6V4a1 1 0 0 1 1-1h4a1 1 0 0 1 1 1v2"/></svg>',
  };
  const CUSTOM_DEV_SVG = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="16 18 22 12 16 6"/><polyline points="8 6 2 12 8 18"/></svg>';

  let _menuEl = null;
  let _menuBtn = null;

  function _render() {
    const container = $("channels-list");
    if (!container) return;
    _closeMenu();
    container.innerHTML = "";

    const channels = ChannelsStore.state.channels;
    const meta = PLATFORM_META();
    const configured = [];
    const unconfigured = [];

    Object.keys(meta).forEach(pid => {
      const serverData = channels.find(c => c.platform == pid) || {};
      const instances = Array.isArray(serverData.instances) ? serverData.instances : [];
      if (instances.length === 0) {
        unconfigured.push(_renderRow(pid, serverData, meta[pid], 0));
        return;
      }
      instances.forEach((inst, idx) => configured.push(_renderRow(pid, inst, meta[pid], idx)));
    });
    unconfigured.push(_renderCustomDevRow());

    container.appendChild(_renderGroup(I18n.t("channels.section.settings"), [
      _renderSettingRow("status-msg-toggle", "statusMessages", ChannelsStore.state.statusMessages, _onStatusMessagesToggle),
      _renderSettingRow("process-msg-toggle", "processMessages", ChannelsStore.state.processMessages, _onProcessMessagesToggle),
      _renderSettingRow("progress-cards-toggle", "progressCards", ChannelsStore.state.progressCards, _onProgressCardsToggle),
    ]));

    if (configured.length > 0) container.appendChild(_renderGroup(I18n.t("channels.section.connected"), configured));
    container.appendChild(_renderGroup(I18n.t("channels.section.unconfigured"), unconfigured));
  }

  function _renderGroup(title, rows) {
    const group = document.createElement("div");
    group.className = "channel-group";
    const header = document.createElement("div");
    header.className = "channel-group-title";
    header.textContent = title;
    const grid = document.createElement("div");
    grid.className = "channel-rows";
    rows.forEach(row => grid.appendChild(row));
    group.appendChild(header);
    group.appendChild(grid);
    return group;
  }

  function _renderRow(platform, data, meta, index = 0) {
    const hasConfig = !!data.has_config;
    // One row per configured instance. The first row keeps the historical DOM
    // ids so existing selectors/tests keep working.
    const instanceId = hasConfig ? (data.id || "default") : null;
    const suffix     = hasConfig && index > 0 ? `-${instanceId}` : "";
    const row = document.createElement("div");
    row.className = "channel-row";
    row.id = `channel-card-${platform}${suffix}`;

    const instanceName = hasConfig ? String(data.name || "").trim() : "";
    const title = instanceName || (index > 0 ? `${meta.name} (${instanceId})` : meta.name);

    // Rows survive a language switch, so the tooltip also carries the lookup
    // key that I18n.applyAll() rewrites in place.
    const action = hasConfig
      ? `${_toggleHtml(platform, !!data.enabled, instanceId, suffix)}
         <button type="button" class="channel-row-btn" data-channel-more="${_esc(platform)}"
           data-channel-instance="${_esc(instanceId)}"
           title="${_esc(I18n.t("channels.btn.more"))}" aria-haspopup="menu" aria-expanded="false">${MORE_SVG}</button>`
      : `<button type="button" class="channel-row-btn" data-channel-setup="${_esc(platform)}"
           data-tooltip="${_esc(I18n.t("channels.btn.setup"))}" data-i18n-tooltip="channels.btn.setup">${PLUS_SVG}</button>`;

    row.innerHTML = `
      <span class="channel-logo ${_esc(meta.logoClass)}">${meta.logo}</span>
      <div class="channel-row-text">
        <div class="channel-row-name">
          <span class="channel-row-title" title="${_esc(title)}">${_esc(title)}</span>
          ${hasConfig ? _statusBadge(!!data.enabled, !!data.running) : ""}
        </div>
        <div class="channel-row-desc" title="${_esc(meta.desc)}">${_esc(meta.desc)}</div>
      </div>
      <div class="channel-row-action">${action}</div>
    `;

    row.querySelector(`#toggle-${platform}${suffix}`)?.addEventListener("change", (ev) => _onToggle(platform, instanceId, ev.target));
    const setupBtn = row.querySelector("[data-channel-setup]");
    setupBtn?.addEventListener("click", () => {
      if (platform === "qq" || platform === "wecom") _openQrBind(null, platform);
      else _openSetup(platform);
    });
    const more = row.querySelector("[data-channel-more]");
    more?.addEventListener("click", (ev) => { ev.stopPropagation(); _toggleMenu(more, platform, instanceId); });
    return row;
  }

  function _statusBadge(enabled, running) {
    if (running) return `<span class="channel-badge channel-badge-ok" title="${_esc(I18n.t("channels.hint.running"))}">${I18n.t("channels.badge.running")}</span>`;
    if (enabled) return `<span class="channel-badge channel-badge-warn" title="${_esc(I18n.t("channels.hint.enabledNotRunning"))}">${I18n.t("channels.badge.notRunning")}</span>`;
    return `<span class="channel-badge channel-badge-off" title="${_esc(I18n.t("channels.hint.disabled"))}">${I18n.t("channels.badge.disabled")}</span>`;
  }

  function _renderCustomDevRow() {
    const row = document.createElement("div");
    row.className = "channel-row";
    const desc = I18n.t("channels.customDev.desc");
    row.innerHTML = `
      <span class="channel-logo channel-logo-custom">${CUSTOM_DEV_SVG}</span>
      <div class="channel-row-text">
        <div class="channel-row-name"><span class="channel-row-title">${_esc(I18n.t("channels.customDev.title"))}</span></div>
        <div class="channel-row-desc" title="${_esc(desc)}">${_esc(desc)}</div>
      </div>
      <div class="channel-row-action">
        <button type="button" class="channel-row-btn" id="btn-custom-dev-guide"
          data-tooltip="${_esc(I18n.t("channels.customDev.btn"))}" data-i18n-tooltip="channels.customDev.btn">${PLUS_SVG}</button>
      </div>
    `;
    row.querySelector("#btn-custom-dev-guide").addEventListener("click", () => {
      Channels.sendToAgent(I18n.t("channels.customDev.prompt"), I18n.t("channels.customDev.title"));
    });
    return row;
  }

  function _renderSettingRow(inputId, key, on, onChange) {
    const aria = I18n.t(`channels.${key}.${on ? "on" : "off"}`);
    const row = document.createElement("div");
    row.className = "channel-row channel-setting-row";
    row.innerHTML = `
      <div class="channel-row-text">
        <div class="channel-row-name"><span class="channel-row-title">${I18n.t(`channels.${key}.label`)}</span></div>
        <div class="channel-row-desc">${I18n.t(`channels.${key}.desc`)}</div>
      </div>
      <div class="channel-row-action">
        <label class="toggle-switch" title="${_esc(aria)}">
          <input type="checkbox" id="${inputId}" ${on ? "checked" : ""} aria-label="${_esc(aria)}">
          <span class="toggle-slider"></span>
        </label>
        <span class="channel-row-btn-spacer" aria-hidden="true"></span>
      </div>
    `;
    row.querySelector(`#${inputId}`).addEventListener("change", (ev) => onChange(ev.target));
    return row;
  }

  function _toggleHtml(platform, enabled, instanceId, suffix = "") {
    const aria = I18n.t(enabled ? "channels.toggle.on" : "channels.toggle.off");
    return `
      <label class="toggle-switch" title="${_esc(aria)}">
        <input type="checkbox" id="toggle-${_esc(platform)}${_esc(suffix)}" ${enabled ? "checked" : ""} aria-label="${_esc(aria)}" data-instance-id="${_esc(instanceId || "")}">
        <span class="toggle-slider"></span>
      </label>
    `;
  }

  // One shared floating menu: rows are rebuilt on every store change, so a
  // menu nested inside a row would vanish mid-interaction.
  function _toggleMenu(btn, platform, instanceId) {
    if (_menuBtn === btn && _menuEl && !_menuEl.hidden) { _closeMenu(); return; }
    _closeMenu();

    if (!_menuEl) {
      _menuEl = document.createElement("div");
      _menuEl.className = "ext-row-menu";
      _menuEl.setAttribute("role", "menu");
      _menuEl.addEventListener("click", _onMenuClick);
      document.body.appendChild(_menuEl);
    }
    const item = (kind, label, danger = false) =>
      `<button type="button" role="menuitem" class="ext-row-menu-item${danger ? " ext-row-menu-danger" : ""}" data-channel-menu="${kind}" data-channel-platform="${_esc(platform)}" data-channel-instance="${_esc(instanceId || "")}">${MENU_ICONS[kind]}<span>${_esc(label)}</span></button>`;
    _menuEl.innerHTML =
      item("test", I18n.t("channels.btn.test")) +
      item("rename", I18n.t("channels.btn.rename")) +
      item("setup", I18n.t("channels.btn.reconfigure")) +
      item("add", I18n.t("channels.btn.addInstance")) +
      (platform === "feishu" ? item("blocklist", I18n.t("channels.btn.blocklist")) : "") +
      // Delete is irreversible and drops the credentials, so it sits behind a
      // rule of its own — same grouping the session actions menu uses.
      '<div class="ext-row-menu-divider"></div>' +
      item("delete", I18n.t("channels.btn.delete"), true);
    _menuEl.hidden = false;
    _menuBtn = btn;
    btn.setAttribute("aria-expanded", "true");

    const rect = btn.getBoundingClientRect();
    const w = _menuEl.offsetWidth;
    const h = _menuEl.offsetHeight;
    let top = rect.bottom + 4;
    if (top + h > window.innerHeight - 8) top = rect.top - h - 4;
    _menuEl.style.left = Math.max(8, Math.min(rect.right - w, window.innerWidth - w - 8)) + "px";
    _menuEl.style.top  = Math.max(8, top) + "px";
  }

  function _closeMenu() {
    if (!_menuEl || _menuEl.hidden) return;
    _menuEl.hidden = true;
    if (_menuBtn) _menuBtn.setAttribute("aria-expanded", "false");
    _menuBtn = null;
  }

  function _onMenuClick(e) {
    const item = e.target.closest("[data-channel-menu]");
    if (!item) return;
    const platform   = item.getAttribute("data-channel-platform");
    const instanceId = item.getAttribute("data-channel-instance");
    const kind       = item.getAttribute("data-channel-menu");
    _closeMenu();
    if (kind === "test") _runTest(platform);
    else if (kind === "add") _openAddInstance(platform);
    else if (kind === "rename") _onRenameInstance(platform, instanceId);
    else if (kind === "blocklist") _openBlockDialog(platform, instanceId);
    else if (kind === "delete") _onDeleteInstance(platform, instanceId);
    else if (platform === "qq" || platform === "wecom") _openQrBind(instanceId, platform);
    else _openSetup(platform, instanceId);
  }

  // Renames an instance. The id is untouched (bindings key on it), so this is
  // a label-only edit and needs no adapter restart — the store reload repaints
  // the row title.
  async function _onRenameInstance(platform, instanceId) {
    const channel = ChannelsStore.state.channels.find(c => c.platform === platform);
    const inst    = (channel?.instances || []).find(i => i.id === instanceId);
    const meta    = PLATFORM_META()[platform];
    const current = String(inst?.name || "").trim();
    // Seed with the name the row is showing, so confirming an unnamed instance
    // pins its default label instead of handing back an empty value (which the
    // prompt treats as "cancelled").
    const name = await Modal.prompt(I18n.t("channels.prompt.rename"), current || meta.name);
    if (name === null) return;                 // cancelled or left blank
    if (name === current) return;              // nothing changed

    try {
      await Channels.rename(platform, instanceId, name);
      Modal.toast(I18n.t("channels.toast.renamed", { name }), "success");
    } catch (e) {
      Modal.toast(I18n.t("channels.toast.renameFail", { msg: e.message }), "error");
    }
  }

  async function _onDeleteInstance(platform, instanceId) {
    const channel = ChannelsStore.state.channels.find(c => c.platform === platform);
    const inst    = (channel?.instances || []).find(i => i.id === instanceId);
    const meta    = PLATFORM_META()[platform];
    const label   = String(inst?.name || "").trim() || `${meta.name} (${instanceId || "default"})`;

    const confirmed = await Modal.confirm(I18n.t("channels.confirm.deleteInstance", { name: label }));
    if (!confirmed) return;

    try {
      await Channels.remove(platform, instanceId);
      Modal.toast(I18n.t("channels.toast.deleted", { name: label }), "success");
    } catch (e) {
      Modal.toast(I18n.t("channels.toast.deleteFail", { msg: e.message }), "error");
    }
  }

  async function _onToggle(platform, instanceId, checkbox) {
    const desired = checkbox.checked;
    checkbox.disabled = true;
    try {
      await Channels.toggle(platform, desired, instanceId);
    } catch (e) {
      checkbox.checked = !desired;
      Modal.toast("Error: " + e.message, "error");
    } finally {
      checkbox.disabled = false;
    }
  }

  async function _onStatusMessagesToggle(checkbox) {
    const desired = checkbox.checked;
    checkbox.disabled = true;
    try {
      await Channels.setStatusMessages(desired);
    } catch (e) {
      checkbox.checked = !desired;
      Modal.toast("Error: " + e.message, "error");
    } finally {
      checkbox.disabled = false;
    }
  }

  async function _onProcessMessagesToggle(checkbox) {
    const desired = checkbox.checked;
    checkbox.disabled = true;
    try {
      await Channels.setProcessMessages(desired);
    } catch (e) {
      checkbox.checked = !desired;
      Modal.toast("Error: " + e.message, "error");
    } finally {
      checkbox.disabled = false;
    }
  }

  async function _onProgressCardsToggle(checkbox) {
    const desired = checkbox.checked;
    checkbox.disabled = true;
    try {
      await Channels.setProgressCards(desired);
    } catch (e) {
      checkbox.checked = !desired;
      Modal.toast("Error: " + e.message, "error");
    } finally {
      checkbox.disabled = false;
    }
  }

  function _runTest(platform) {
    const meta = PLATFORM_META()[platform];
    return Channels.runTest(meta.testCmd, `Channel E2E Test — ${meta.name}`);
  }

  function _openSetup(platform, instanceId) {
    const meta = PLATFORM_META()[platform];
    const extra = instanceId && instanceId !== "default"
      ? `\n\nUpdate only the instance with instance_id "${instanceId}". Keep other instances unchanged.`
      : "";
    return Channels.openSetup(`${meta.setupCmd}${extra}`, `Channel Setup — ${meta.name}`);
  }

  function _openAddInstance(platform) {
    const meta = PLATFORM_META()[platform];
    if (platform === "qq" || platform === "wecom") return _openQrBind(_nextInstanceId(platform), platform);
    return Channels.sendToAgent(
      I18n.t("channels.prompt.addInstance", { platform: meta.name, cmd: meta.setupCmd }),
      `Channel Setup — ${meta.name}`
    );
  }

  // Pick a free client-side id for a new instance; the QR flow has no agent
  // step to ask the user for a name first.
  function _nextInstanceId(platform) {
    const serverData = ChannelsStore.state.channels.find(c => c.platform === platform) || {};
    const used = (serverData.instances || []).map(i => i.id);
    let n = used.length + 1;
    while (used.includes(`${platform}-${n}`)) n += 1;
    return `${platform}-${n}`;
  }

  // ── One-click QR bind (QQ official page / WeCom QR) ──────────────────────

  const REFRESH_SVG = `<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M21 12a9 9 0 1 1-2.64-6.36"/><polyline points="21 3 21 9 15 9"/></svg>`;

  // Per-platform copy and QR rendering. QQ embeds Tencent's official connect
  // page in an iframe; WeCom hands back an auth URL that is rendered locally
  // with the bundled qrcode-generator library.
  const QR_BIND_FLOWS = {
    qq: {
      titleKey:          "channels.qq.qr.title",
      hintKey:           "channels.qq.qr.hint",
      waitingKey:        "channels.qq.qr.waiting",
      successKey:        "channels.qq.qr.success",
      successDescKey:    "channels.qq.qr.successDesc",
      doneKey:           "channels.qq.qr.done",
      expiredKey:        "channels.qq.qr.expired",
      sessionExpiredKey: "channels.qq.qr.sessionExpired",
      wrapClass:         "",
      renderCode: (task) => `<iframe class="qq-qr-frame" id="qq-qr-frame" src="${_esc(task.connectUrl)}" title="${_esc(I18n.t("channels.qq.qr.title"))}" referrerpolicy="no-referrer" scrolling="no"></iframe>`,
      updateCode: (task) => { $("qq-qr-frame").src = task.connectUrl; $("qq-qr-open").href = task.connectUrl; },
      leadAction: (task) => `<a class="qq-qr-open-btn" id="qq-qr-open" href="${_esc(task.connectUrl)}" target="_blank" rel="noopener">
              ${_esc(I18n.t("channels.qq.qr.open"))}
            </a>`,
    },
    wecom: {
      titleKey:          "channels.wecom.qr.title",
      hintKey:           "channels.wecom.qr.hint",
      waitingKey:        "channels.wecom.qr.waiting",
      successKey:        "channels.wecom.qr.success",
      successDescKey:    "channels.wecom.qr.successDesc",
      doneKey:           "channels.wecom.qr.done",
      expiredKey:        "channels.wecom.qr.expired",
      sessionExpiredKey: "channels.wecom.qr.sessionExpired",
      wrapClass:         "qq-qr-code-wrap",
      renderCode: (task) => `
            <div class="qq-qr-code-card">
              <div class="qq-qr-code-title">${_esc(I18n.t("channels.wecom.qr.cardTitle"))}</div>
              <div class="qq-qr-code" id="qq-qr-code">${_qrSvg(task.connectUrl)}</div>
              <div class="qq-qr-code-note">${_esc(I18n.t("channels.wecom.qr.cardNote"))}</div>
            </div>`,
      updateCode: (task) => { $("qq-qr-code").innerHTML = _qrSvg(task.connectUrl); },
      // The auth URL only works on a phone, so there is no "open" link here.
      leadAction: () => `<button type="button" class="qq-qr-copy-btn" id="qq-qr-manual">${_esc(I18n.t("channels.wecom.qr.manual"))}</button>`,
    },
  };

  function _qrSvg(text) {
    const qr = qrcode(0, "M");
    qr.addData(text);
    qr.make();
    return qr.createSvgTag({ cellSize: 6, margin: 24, scalable: true });
  }

  let _qrPollTimer = null;
  let _qrExpireTimer = null;
  let _qrAbort = false;

  function _stopQrPolling() {
    if (_qrPollTimer) { clearTimeout(_qrPollTimer); _qrPollTimer = null; }
    if (_qrExpireTimer) { clearTimeout(_qrExpireTimer); _qrExpireTimer = null; }
    _qrAbort = true;
  }

  async function _startQrTask(instanceId, platform) {
    _stopQrPolling();
    const task = await Channels.qrStart(platform, instanceId);
    _qrAbort = false;
    return task;
  }

  async function _openQrBind(instanceId, platform = "qq") {
    const flow = QR_BIND_FLOWS[platform] || QR_BIND_FLOWS.qq;
    let task;
    try {
      task = await _startQrTask(instanceId, platform);
    } catch (e) {
      // WeCom's QR endpoint is undocumented; fall back to the manual flow
      // instead of leaving the user stuck.
      if (platform === "wecom") {
        Modal.toast(I18n.t("channels.wecom.qr.startFailed", { msg: e.message }), "error");
        return _openSetup(platform);
      }
      Modal.toast("Error: " + e.message, "error");
      return;
    }

    const existing = $("qq-qr-overlay");
    if (existing) existing.remove();

    const overlay = document.createElement("div");
    overlay.id = "qq-qr-overlay";
    overlay.className = "modal-overlay";
    overlay.innerHTML = `
      <div class="modal-box qq-qr-modal" role="dialog" aria-modal="true" aria-labelledby="qq-qr-title">
        <button type="button" class="modal-close-btn" id="qq-qr-close" aria-label="${_esc(I18n.t("modal.close"))}"></button>
        <h3 id="qq-qr-title">${_esc(I18n.t(flow.titleKey))}</h3>
        <div class="qq-qr-pending" id="qq-qr-pending">
          <p class="qq-qr-hint">${_esc(I18n.t(flow.hintKey))}</p>
          <div class="qq-qr-frame-wrap${flow.wrapClass ? " " + flow.wrapClass : ""}" id="qq-qr-frame-wrap">
            ${flow.renderCode(task)}
            <button type="button" class="qq-qr-refresh" id="qq-qr-refresh" hidden>
              <span class="qq-qr-refresh-icon">${REFRESH_SVG}</span>
              <span id="qq-qr-refresh-text"></span>
            </button>
          </div>
          <div class="qq-qr-status" id="qq-qr-status">${_esc(I18n.t(flow.waitingKey))}</div>
          <div class="qq-qr-actions">
            ${flow.leadAction(task)}
            <button type="button" class="qq-qr-copy-btn" id="qq-qr-copy">${_esc(I18n.t("channels.qq.qr.copy"))}</button>
          </div>
        </div>
        <div class="qq-qr-success" id="qq-qr-success" hidden>
          <div class="qq-qr-success-title">${_esc(I18n.t(flow.successKey))}</div>
          <p class="qq-qr-hint">${_esc(I18n.t(flow.successDescKey))}</p>
          <button type="button" class="qq-qr-open-btn" id="qq-qr-done">${_esc(I18n.t(flow.doneKey))}</button>
        </div>
      </div>
    `;
    document.body.appendChild(overlay);

    let bound = false;
    const closeModal = () => { _stopQrPolling(); overlay.remove(); };
    // While waiting, a stray backdrop click would drop the bind before the scan lands.
    overlay.addEventListener("click", (e) => { if (e.target === overlay && bound) closeModal(); });
    $("qq-qr-close").addEventListener("click", closeModal);
    $("qq-qr-done").addEventListener("click", closeModal);
    $("qq-qr-copy")?.addEventListener("click", async () => {
      try {
        await navigator.clipboard.writeText(task.connectUrl);
        const btn = $("qq-qr-copy");
        const original = btn.textContent;
        btn.textContent = I18n.t("channels.qq.qr.copied");
        setTimeout(() => { btn.textContent = original; }, 1500);
      } catch (_) { /* ignore */ }
    });
    $("qq-qr-manual")?.addEventListener("click", () => {
      closeModal();
      _openSetup(platform);
    });

    const showExpired = (key) => {
      _stopQrPolling();
      $("qq-qr-frame-wrap").classList.add("expired");
      const i18nKey = key === "channels.qq.qr.sessionExpired" ? flow.sessionExpiredKey : flow.expiredKey;
      $("qq-qr-refresh-text").textContent = I18n.t(i18nKey);
      $("qq-qr-refresh").hidden = false;
      $("qq-qr-status").textContent = "";
    };

    // The WeCom API reports an expired code as "pending", so the modal keeps
    // its own countdown from the lifetime returned by the server.
    const armExpiry = (t) => {
      if (_qrExpireTimer) { clearTimeout(_qrExpireTimer); _qrExpireTimer = null; }
      if (t.expiresIn > 0) _qrExpireTimer = setTimeout(() => showExpired("channels.qq.qr.expired"), t.expiresIn * 1000);
    };

    $("qq-qr-refresh").addEventListener("click", async () => {
      const btn = $("qq-qr-refresh");
      btn.disabled = true;
      try {
        task = await _startQrTask(instanceId, platform);
      } catch (e) {
        Modal.toast("Error: " + e.message, "error");
        btn.disabled = false;
        return;
      }
      flow.updateCode(task);
      $("qq-qr-frame-wrap").classList.remove("expired");
      btn.hidden = true;
      btn.disabled = false;
      $("qq-qr-status").textContent = I18n.t(flow.waitingKey);
      armExpiry(task);
      _pollQr(task.taskId, platform, { onSuccess, onExpired: showExpired });
    });

    const onSuccess = () => {
      bound = true;
      $("qq-qr-pending").hidden = true;
      $("qq-qr-success").hidden = false;
      $("qq-qr-done").focus();
    };

    armExpiry(task);
    _pollQr(task.taskId, platform, { onSuccess, onExpired: showExpired });
  }

  function _pollQr(taskId, platform, { onSuccess, onExpired }) {
    const POLL_MS = 2000;
    const tick = async () => {
      if (_qrAbort) return;
      let keepGoing = true;
      try {
        const status = await Channels.qrPoll(platform, taskId);
        if (_qrAbort) return;
        if (status === "completed") {
          _stopQrPolling();
          onSuccess();
          await Channels.load({ silent: true });
          return;
        }
        if (status === "expired") {
          onExpired("channels.qq.qr.expired");
          return;
        }
      } catch (e) {
        if (_qrAbort) return;
        // 404/422 means the session was pruned (~600 s TTL): offer a refresh
        // instead of spinning on the stale code forever.
        if (e.status === 404 || e.status === 422) {
          onExpired("channels.qq.qr.sessionExpired");
          keepGoing = false;
        }
        // Other errors (network blips) keep polling.
      }
      if (keepGoing && !_qrAbort) _qrPollTimer = setTimeout(tick, POLL_MS);
    };
    _qrPollTimer = setTimeout(tick, POLL_MS);
  }

  // ── Blocked users (Feishu) ────────────────────────────────────────────────
  //
  // The blacklist is instance-wide: one open_id list covers every group and
  // direct chat of this account. The dialog is only a picker — group members
  // come from the Feishu chat API, recent people from sessions already on
  // disk (no extra scope needed).

  let _blockState = null;

  function _blockedFromStore(platform, instanceId) {
    const channel = ChannelsStore.state.channels.find(c => c.platform === platform);
    const inst    = (channel?.instances || []).find(i => i.id === (instanceId || "default"));
    return Array.isArray(inst?.blocked_users) ? inst.blocked_users.map(String) : [];
  }

  function _shortId(id) {
    const s = String(id || "");
    return s.length > 14 ? `${s.slice(0, 12)}…` : s;
  }

  function _blockAvatarHtml(name, avatar) {
    if (avatar && /^https?:\/\//.test(avatar)) {
      return `<span class="channel-block-avatar"><img src="${_esc(avatar)}" alt="" referrerpolicy="no-referrer"></span>`;
    }
    const ch = String(name || "").trim().charAt(0).toUpperCase();
    if (!ch) {
      return `<span class="channel-block-avatar"><svg width="12" height="12" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M20 21v-2a4 4 0 0 0-4-4H8a4 4 0 0 0-4 4v2"/><circle cx="12" cy="7" r="4"/></svg></span>`;
    }
    return `<span class="channel-block-avatar">${_esc(ch)}</span>`;
  }

  function _blockRowHtml(openId, name, avatar) {
    const state = _blockState;
    const blocked = !!state && state.blocked.includes(openId);
    const label = blocked ? I18n.t("channels.block.btn.unblock") : I18n.t("channels.block.btn.block");
    const display = name
      ? `<span class="channel-block-name">${_esc(name)}</span><span class="channel-block-id">${_esc(_shortId(openId))}</span>`
      : `<span class="channel-block-id">${_esc(openId)}</span>`;
    return `<div class="channel-block-row">
      ${_blockAvatarHtml(name, avatar)}
      ${display}
      <button type="button" class="channel-block-btn${blocked ? " is-danger" : ""}" data-block-toggle="${_esc(openId)}">${_esc(label)}</button>
    </div>`;
  }

  function _openBlockDialog(platform, instanceId) {
    const existing = $("channel-block-overlay");
    if (existing) existing.remove();

    const state = {
      platform,
      instanceId: instanceId || "default",
      blocked: _blockedFromStore(platform, instanceId),
      names: {},
      avatars: {},
      chats: [],
      chatId: "",
      members: [],
      recent: [],
      search: "",
      loadingMembers: true,
      memberError: false,
      loadingRecent: true,
      chatSelect: null,
    };
    _blockState = state;

    const overlay = document.createElement("div");
    overlay.id = "channel-block-overlay";
    overlay.className = "modal-overlay";
    overlay.innerHTML = `
      <div class="modal-box channel-block-modal" role="dialog" aria-modal="true" aria-labelledby="channel-block-title">
        <button type="button" class="modal-close-btn" id="channel-block-close" aria-label="${_esc(I18n.t("modal.close"))}"></button>
        <h3 id="channel-block-title">${_esc(I18n.t("channels.block.title"))}</h3>
        <p class="channel-block-desc">${_esc(I18n.t("channels.block.desc"))}</p>
        <div class="channel-block-body">
          <div>
            <div class="channel-block-section-title" id="channel-block-blocked-title"></div>
            <div class="channel-block-items" id="channel-block-blocked-list"></div>
          </div>
          <div>
            <div class="channel-block-section-title">${_esc(I18n.t("channels.block.section.members"))}</div>
            <div class="channel-block-picker">
              <div class="custom-select-wrapper" id="channel-block-chat">
                <div class="custom-select-trigger" tabindex="0" aria-label="${_esc(I18n.t("channels.block.groupPlaceholder"))}">
                  <span class="custom-select-value placeholder"><span class="skel channel-block-skel-trigger"></span></span>
                  <svg class="custom-select-arrow" fill="none" stroke="currentColor" viewBox="0 0 24 24"><path stroke-linecap="round" stroke-linejoin="round" stroke-width="2" d="M19 9l-7 7-7-7"></path></svg>
                </div>
                <div class="custom-select-dropdown"></div>
              </div>
              <input type="text" id="channel-block-search" placeholder="${_esc(I18n.t("channels.block.searchPlaceholder"))}" autocomplete="off" spellcheck="false">
            </div>
            <div class="channel-block-notice" id="channel-block-members-notice" hidden></div>
            <div class="channel-block-items" id="channel-block-members-list"></div>
          </div>
          <div>
            <div class="channel-block-section-title">${_esc(I18n.t("channels.block.section.recent"))}</div>
            <div class="channel-block-items" id="channel-block-recent-list"></div>
          </div>
        </div>
      </div>
    `;
    document.body.appendChild(overlay);

    const close = () => {
      document.removeEventListener("keydown", onKey);
      window.CustomSelect.closeAll();
      overlay.remove();
      if (_blockState === state) _blockState = null;
    };
    const onKey = (ev) => { if (ev.key === "Escape") close(); };
    document.addEventListener("keydown", onKey);
    overlay.addEventListener("click", (e) => {
      if (e.target === overlay) return close();
      const toggle = e.target.closest("[data-block-toggle]");
      if (toggle) _onBlockToggle(toggle.getAttribute("data-block-toggle"));
    });
    $("channel-block-close").addEventListener("click", close);
    const chatWrap = $("channel-block-chat");
    state.chatSelect = window.CustomSelect.init({
      trigger: chatWrap.querySelector(".custom-select-trigger"),
      dropdown: chatWrap.querySelector(".custom-select-dropdown"),
      portal: true,
      onSelect: (value) => {
        state.chatId = value;
        _loadBlockMembers();
      },
    });
    $("channel-block-search").addEventListener("input", (e) => {
      state.search = e.target.value.trim().toLowerCase();
      _renderBlockMembersList();
    });

    _renderBlockBlocked();
    _renderBlockMembersList();
    _renderBlockRecent();
    _loadBlockChats();
    _loadBlockRecent();
  }

  function _renderBlockChats(options, selected) {
    const state = _blockState;
    if (!state || !state.chatSelect) return;
    const dropdown = $("channel-block-chat").querySelector(".custom-select-dropdown");
    dropdown.innerHTML = options.map(o =>
      `<div class="custom-select-option" data-value="${_esc(o.chat_id)}" data-label="${_esc(o.label)}">${_esc(o.label)}</div>`
    ).join("");
    const picked = options.find(o => o.chat_id === selected);
    state.chatSelect.setValue(selected || "", picked ? picked.label : "");
  }

  function _setBlockChatPlaceholder(text) {
    const span = $("channel-block-chat").querySelector(".custom-select-value");
    span.textContent = text;
    span.classList.add("placeholder");
  }

  function _setBlockChatSkeleton() {
    const span = $("channel-block-chat").querySelector(".custom-select-value");
    span.innerHTML = `<span class="skel channel-block-skel-trigger"></span>`;
    span.classList.add("placeholder");
  }

  function _blockSkelRows(count) {
    const row = `<div class="channel-block-skel" aria-hidden="true">
        <span class="skel channel-block-skel-avatar"></span>
        <span class="skel channel-block-skel-name"></span>
        <span class="skel channel-block-skel-id"></span>
      </div>`;
    let html = "";
    for (let i = 0; i < count; i++) html += row;
    return html;
  }

  async function _loadBlockChats() {
    const state = _blockState;
    if (!state) return;
    _setBlockChatSkeleton();

    let data;
    try {
      data = await Channels.feishuChats(state.instanceId);
    } catch (e) {
      data = { ok: false, error: e.message };
    }
    if (_blockState !== state) return;

    if (!data.ok) {
      _setBlockChatPlaceholder(I18n.t("channels.block.groupPlaceholder"));
      _showBlockMembersNotice(data);
      state.loadingMembers = false;
      _renderBlockMembersList();
      return;
    }
    state.chats = data.chats || [];
    if (state.chats.length === 0) {
      _setBlockChatPlaceholder(I18n.t("channels.block.groupPlaceholder"));
      _showBlockMembersNotice({ message: I18n.t("channels.block.noGroups") });
      state.loadingMembers = false;
      _renderBlockMembersList();
      return;
    }
    const options = state.chats.map(c => ({
      chat_id: c.chat_id,
      label: `${c.name || _shortId(c.chat_id)}${c.member_count > 0 ? ` (${c.member_count})` : ""}`,
    }));
    state.chatId = options[0].chat_id;
    _renderBlockChats(options, state.chatId);
    _showBlockMembersNotice(null);
    _loadBlockMembers();
  }

  async function _loadBlockMembers() {
    const state = _blockState;
    if (!state || !state.chatId) return;
    const chatId = state.chatId;
    state.loadingMembers = true;
    state.memberError = false;
    state.members = [];
    _renderBlockMembersList();

    let data;
    try {
      data = await Channels.feishuChatMembers(chatId, state.instanceId);
    } catch (e) {
      data = { ok: false, error: e.message };
    }
    if (_blockState !== state || state.chatId !== chatId) return;

    state.loadingMembers = false;
    if (!data.ok) {
      state.memberError = true;
      _showBlockMembersNotice(data);
      _renderBlockMembersList();
      return;
    }
    _showBlockMembersNotice(null);
    state.members = data.members || [];
    state.members.forEach(m => {
      if (!m.open_id) return;
      state.names[m.open_id] = m.name || "";
      state.avatars[m.open_id] = m.avatar || "";
    });
    _renderBlockMembersList();
    _renderBlockBlocked();
  }

  async function _loadBlockRecent() {
    const state = _blockState;
    if (!state) return;
    let data;
    try {
      data = await Channels.feishuRecentUsers(state.instanceId);
    } catch (e) {
      data = { ok: false, error: e.message };
    }
    if (_blockState !== state) return;

    state.loadingRecent = false;
    state.recent = data.ok ? (data.users || []) : [];
    _renderBlockRecent();
  }

  function _showBlockMembersNotice(info) {
    const el = $("channel-block-members-notice");
    if (!el) return;
    if (!info) {
      el.hidden = true;
      el.innerHTML = "";
      return;
    }
    if (info.need_scope) {
      // im:chat:readonly alone unlocks both the chat list and the member list APIs.
      const list = info.required_scopes || [];
      const scopes = list.includes("im:chat:readonly") || !list.length ? "im:chat:readonly" : list[0];
      const url = String(info.auth_url || "");
      const link = /^https?:\/\//.test(url)
        ? ` <a href="${_esc(url)}" target="_blank" rel="noopener">${_esc(I18n.t("channels.block.grant"))}</a>`
        : "";
      el.innerHTML = `${_esc(I18n.t("channels.block.needScope", { scopes }))}${link}`;
    } else {
      el.textContent = info.message || info.error || "";
    }
    el.hidden = false;
  }

  function _renderBlockBlocked() {
    const state = _blockState;
    const title = $("channel-block-blocked-title");
    const list  = $("channel-block-blocked-list");
    if (!state || !title || !list) return;
    title.textContent = I18n.t("channels.block.section.blocked", { count: state.blocked.length });
    list.innerHTML = state.blocked.length
      ? state.blocked.map(id => _blockRowHtml(id, state.names[id] || "", state.avatars[id] || "")).join("")
      : `<div class="channel-block-empty">${_esc(I18n.t("channels.block.empty.blocked"))}</div>`;
  }

  function _renderBlockMembersList() {
    const state = _blockState;
    const list  = $("channel-block-members-list");
    if (!state || !list) return;
    if (state.loadingMembers) {
      list.innerHTML = _blockSkelRows(4);
      return;
    }
    if (!state.members.length) {
      list.innerHTML = state.chatId && !state.memberError
        ? `<div class="channel-block-empty">${_esc(I18n.t("channels.block.noMembers"))}</div>`
        : "";
      return;
    }
    const q = state.search;
    const rows = state.members.filter(m => !q ||
      (m.name || "").toLowerCase().includes(q) ||
      (m.open_id || "").toLowerCase().includes(q));
    list.innerHTML = rows.length
      ? rows.map(m => _blockRowHtml(m.open_id, m.name || "", m.avatar || "")).join("")
      : `<div class="channel-block-empty">${_esc(I18n.t("channels.block.noMembers"))}</div>`;
  }

  function _renderBlockRecent() {
    const state = _blockState;
    const list  = $("channel-block-recent-list");
    if (!state || !list) return;
    if (state.loadingRecent) {
      list.innerHTML = _blockSkelRows(3);
      return;
    }
    const rows = state.recent.filter(u => !state.blocked.includes(u.user_id));
    list.innerHTML = rows.length
      ? rows.map(u => _blockRowHtml(u.user_id, u.session_name || "", "")).join("")
      : `<div class="channel-block-empty">${_esc(I18n.t("channels.block.noRecent"))}</div>`;
  }

  async function _onBlockToggle(openId) {
    const state = _blockState;
    if (!state || !openId) return;
    const previous = state.blocked;
    const next = previous.includes(openId)
      ? previous.filter(id => id !== openId)
      : previous.concat([openId]);
    state.blocked = next;
    _renderBlockBlocked();
    _renderBlockMembersList();
    _renderBlockRecent();
    try {
      await Channels.setBlockedUsers(state.platform, state.instanceId, next);
    } catch (e) {
      state.blocked = previous;
      _renderBlockBlocked();
      _renderBlockMembersList();
      _renderBlockRecent();
      Modal.toast(I18n.t("channels.block.toast.fail", { msg: e.message }), "error");
    }
  }

  function _esc(str) {
    return String(str || "")
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function _renderLoading() {
    const container = $("channels-list");
    if (container) container.innerHTML = `<div class="channel-loading">${I18n.t("channels.loading")}</div>`;
  }

  function _renderError(payload) {
    const container = $("channels-list");
    if (container) container.innerHTML = `<div class="channel-error">${I18n.t("channels.loadError", { msg: _esc(payload.message) })}</div>`;
  }

  function _subscribe() {
    Channels.on("channels:loading", _renderLoading);
    Channels.on("channels:changed", _render);
    Channels.on("channels:error", _renderError);
    document.addEventListener("click", (e) => {
      if (!e.target.closest("[data-channel-more]") && !e.target.closest(".ext-row-menu")) _closeMenu();
    });
    document.addEventListener("keydown", (e) => { if (e.key === "Escape") _closeMenu(); });
    window.addEventListener("resize", _closeMenu);
    window.addEventListener("scroll", _closeMenu, true);
  }

  const viewApi = {
    init() { /* subscriptions wired at load; panel data loads on onPanelShow */ },
    onPanelShow() { return Channels.load(); },
  };

  return { init: _subscribe, api: viewApi };
})();

Object.assign(Channels, ChannelsView.api);
ChannelsView.init();
