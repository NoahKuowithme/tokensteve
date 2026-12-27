// TokenSteve GNOME Shell extension: top-bar pill + popup report.
// Data: /usr/bin/tokensteve --json (same backend as the KDE widget).
import GObject from 'gi://GObject';
import St from 'gi://St';
import Gio from 'gi://Gio';
import GLib from 'gi://GLib';
import Clutter from 'gi://Clutter';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';

function fmt(n) {
    if (n >= 1e9) return (n / 1e9).toFixed(2) + 'B';
    if (n >= 1e6) return (n / 1e6).toFixed(2) + 'M';
    if (n >= 1e3) return (n / 1e3).toFixed(1) + 'K';
    return String(n);
}

const Indicator = GObject.registerClass(
class Indicator extends PanelMenu.Button {
    _init() {
        super._init(0.0, 'TokenSteve');
        this._label = new St.Label({
            text: '⛏ …',
            y_align: Clutter.ActorAlign.CENTER,
            style: 'background-color: #000; color: #fff; border-radius: 999px; padding: 2px 12px; font-weight: bold;',
        });
        this.add_child(this._label);
        this._timer = GLib.timeout_add_seconds(GLib.PRIORITY_DEFAULT, 30,
            () => { this._refresh(); return GLib.SOURCE_CONTINUE; });
        this._refresh();
    }

    _refresh() {
        try {
            const proc = Gio.Subprocess.new(
                ['tokensteve', '--json'],
                Gio.SubprocessFlags.STDOUT_PIPE | Gio.SubprocessFlags.STDERR_SILENCE);
            proc.communicate_utf8_async(null, null, (p, res) => {
                try {
                    const [, stdout] = p.communicate_utf8_finish(res);
                    this._render(JSON.parse(stdout));
                } catch (e) {
                    this._label.text = '⛏ ?';
                }
            });
        } catch (e) {
            this._label.text = '⛏ ?';
        }
    }

    _render(report) {
        const today = report.totals.today.total;
        let quota = '';
        for (const p of report.providers) {
            if (p.rate_limits && p.rate_limits.length > 0) {
                quota = ` ${Math.round(p.rate_limits[0].used_percent)}%`;
                break;
            }
        }
        this._label.text = `⛏ ${fmt(today)}${quota}`;
        this.menu.removeAll();
        const add = text => this.menu.addMenuItem(
            new PopupMenu.PopupMenuItem(text, {reactive: false}));
        add(`今天 ${fmt(today)} · 7 天 ${fmt(report.totals['7d'].total)} · 30 天 ${fmt(report.totals['30d'].total)}`);
        for (const p of report.providers) {
            if (p.rate_limits && p.rate_limits.length > 0) {
                for (const l of p.rate_limits)
                    add(`${p.name} ${l.label} ${Math.round(l.used_percent)}%${l.resets_at ? ' · ' + l.resets_at.replace('T', ' ').slice(5, 16) + ' 重置' : ''}`);
            }
        }
        if (report.top_models.length > 0)
            add(`燒最兇 ${report.top_models[0].label} ${Math.round(report.top_models[0].share_30d_percent)}%`);
        const refresh = new PopupMenu.PopupMenuItem('重新整理');
        refresh.connect('activate', () => this._refresh());
        this.menu.addMenuItem(refresh);
    }

    destroy() {
        if (this._timer) GLib.source_remove(this._timer);
        super.destroy();
    }
});

export default class TokenSteveExtension extends Extension {
    enable() {
        this._indicator = new Indicator();
        Main.panel.addToStatusArea(this.uuid, this._indicator);
    }
    disable() {
        this._indicator.destroy();
        this._indicator = null;
    }
}
