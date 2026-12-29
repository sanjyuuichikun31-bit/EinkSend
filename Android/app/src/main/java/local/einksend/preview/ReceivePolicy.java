package local.einksend.preview;

final class ReceivePolicy {
    enum Mode { STOPPED, SLEEP, WAIT_NETWORK, PERMISSION, LISTEN }
    static Mode mode(boolean enabled, boolean interactive, boolean allowed, boolean wifi){
        if(!enabled)return Mode.STOPPED;
        if(!interactive)return Mode.SLEEP;
        if(!allowed)return Mode.PERMISSION;
        return wifi?Mode.LISTEN:Mode.WAIT_NETWORK;
    }
}
