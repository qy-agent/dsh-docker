for chromium_argument in "$@"; do
    shift
    case "$chromium_argument" in
        --no-sandbox|--no-sandbox=*) continue ;;
    esac
    set -- "$@" "$chromium_argument"
done
unset chromium_argument
