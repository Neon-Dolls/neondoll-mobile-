import 'package:flutter/material.dart';

import 'body_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final controller = BodyController();
  runApp(NeonDollApp(controller: controller));
  controller.restore();
}

class NeonDollApp extends StatelessWidget {
  const NeonDollApp({super.key, required this.controller});
  final BodyController controller;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'NeonDoll',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xffe738ff),
        brightness: Brightness.dark,
      ),
      useMaterial3: true,
    ),
    home: Home(controller: controller),
  );
}

class Home extends StatefulWidget {
  const Home({super.key, required this.controller});
  final BodyController controller;
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final chat = TextEditingController();
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller;
      return Scaffold(
        appBar: AppBar(
          title: const Text('NeonDoll'),
          actions: [
            IconButton(
              onPressed: c.state == LinkState.paired ? c.connect : null,
              icon: const Icon(Icons.refresh),
              tooltip: 'Reconnect',
            ),
            IconButton(
              onPressed: c.state.index >= LinkState.tunnelUp.index
                  ? c.disconnect
                  : null,
              icon: const Icon(Icons.link_off),
              tooltip: 'Drop tunnel',
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              _identity(c),
              if (c.state == LinkState.unpaired)
                Expanded(child: _Enrollment(controller: c))
              else ...[
                Expanded(
                  child: ListView.builder(
                    padding: const EdgeInsets.all(12),
                    itemCount: c.messages.length,
                    itemBuilder: (_, i) {
                      final line = c.messages[i];
                      return Align(
                        alignment: line.mine
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: Card(
                          color: line.mine
                              ? Theme.of(context).colorScheme.primaryContainer
                              : null,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(line.text),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                  child: Row(
                    children: [
                      IconButton(
                        onPressed: () => _savePlace(context, c),
                        icon: const Icon(Icons.add_location_alt),
                        tooltip: 'Save current position as a named place',
                      ),
                      Expanded(
                        child: TextField(
                          controller: chat,
                          enabled: c.state == LinkState.coreAuthenticated,
                          decoration: const InputDecoration(
                            hintText: 'Message your Doll',
                            border: OutlineInputBorder(),
                          ),
                          onSubmitted: (_) => _send(c),
                        ),
                      ),
                      IconButton(
                        onPressed: c.state == LinkState.coreAuthenticated
                            ? () => _send(c)
                            : null,
                        icon: const Icon(Icons.send),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    },
  );

  Widget _identity(BodyController c) => Card(
    margin: const EdgeInsets.all(12),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Row(
        children: [
          CircleAvatar(
            radius: 34,
            backgroundColor: const Color(0xffe738ff),
            child: const Text(
              'ND',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(c.dollName, style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    _stateChip(
                      'Paired',
                      c.state.index >= LinkState.paired.index,
                    ),
                    _stateChip(
                      'Tunnel',
                      c.state.index >= LinkState.tunnelUp.index,
                    ),
                    _stateChip(
                      'Core auth',
                      c.state == LinkState.coreAuthenticated,
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(c.statusDetail),
                if (c.savedPlace != null)
                  Text(
                    '${c.savedPlace!.name} · reporting ${c.reportingActive ? 'on' : 'off (Core controlled)'}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _stateChip(String name, bool active) => Chip(
    avatar: Icon(
      active ? Icons.check_circle : Icons.circle_outlined,
      size: 17,
      color: active ? Colors.greenAccent : Colors.grey,
    ),
    label: Text(name),
  );
  void _send(BodyController c) {
    final value = chat.text;
    chat.clear();
    c.sendChat(value);
  }

  Future<void> _savePlace(BuildContext context, BodyController c) async {
    final name = TextEditingController();
    final radius = TextEditingController(text: '100');
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Save named place'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Local name'),
            ),
            TextField(
              controller: radius,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Radius (meters)'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Save current position'),
          ),
        ],
      ),
    );
    if (save == true && name.text.trim().isNotEmpty) {
      try {
        await c.savePlace(name.text.trim(), double.parse(radius.text));
      } catch (error) {
        if (context.mounted)
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }
}

class _Enrollment extends StatefulWidget {
  const _Enrollment({required this.controller});
  final BodyController controller;
  @override
  State<_Enrollment> createState() => _EnrollmentState();
}

class _EnrollmentState extends State<_Enrollment> {
  final invitation = TextEditingController();
  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text('Pair this Body', style: Theme.of(context).textTheme.headlineSmall),
      const SizedBox(height: 8),
      const Text(
        'Paste a canonical Core enrollment invitation. The HTTPS endpoint is used only for enrollment; tunnel configuration must be explicitly provisioned by Core.',
      ),
      const SizedBox(height: 16),
      TextField(
        controller: invitation,
        minLines: 8,
        maxLines: 14,
        decoration: const InputDecoration(
          border: OutlineInputBorder(),
          labelText: 'Invitation JSON',
        ),
      ),
      const SizedBox(height: 12),
      FilledButton.icon(
        onPressed: widget.controller.busy
            ? null
            : () async {
                try {
                  await widget.controller.enroll(invitation.text);
                } catch (error) {
                  if (context.mounted)
                    ScaffoldMessenger.of(context)
                        .showSnackBar(SnackBar(content: Text('$error')));
                }
              },
        icon: const Icon(Icons.vpn_key),
        label: Text(widget.controller.busy ? 'Pairing…' : 'Pair and connect'),
      ),
    ],
  );
}
