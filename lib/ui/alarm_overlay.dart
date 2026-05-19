import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../providers/drowsiness_provider.dart';

class AlarmOverlay extends StatefulWidget {
  final bool isActive;

  const AlarmOverlay({super.key, required this.isActive});

  @override
  State<AlarmOverlay> createState() => _AlarmOverlayState();
}

class _AlarmOverlayState extends State<AlarmOverlay> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<double> _animation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: const Duration(milliseconds: 300),
      vsync: this,
    );
    _animation = Tween<double>(begin: 0.0, end: 1.0).animate(
      CurvedAnimation(parent: _controller, curve: Curves.easeInOut),
    );

    if (widget.isActive) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void didUpdateWidget(AlarmOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive) {
      _controller.repeat(reverse: true);
    } else {
      _controller.stop();
      _controller.reset();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isActive) return const SizedBox.shrink();

    // Look at the live state of the provider to determine what text to display
    final provider = Provider.of<DrowsinessProvider>(context, listen: false);
    final isSosTriggered = provider.isSOSActive;

    // Dynamic Text Configurations based on the machine state
    final String mainTitle = isSosTriggered ? 'EMERGENCY SOS ACTIVE' : 'DROWSINESS DETECTED';
    final String subTitle = isSosTriggered ? 'HELP ROUTE BIAS ARMED' : 'WAKE UP IMMEDIATELY!';
    final IconData bannerIcon = isSosTriggered ? Icons.emergency_share_rounded : Icons.warning_amber_rounded;

    return AnimatedBuilder(
      animation: _animation,
      builder: (context, child) {
        return Container(
          color: Colors.red.withOpacity(0.7 + (0.3 * _animation.value)),
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  bannerIcon,
                  color: Colors.white,
                  size: 80,
                ),
                const SizedBox(height: 24),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20.0),
                  child: Text(
                    mainTitle,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 28,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1.0,
                      shadows: [
                        Shadow(
                          color: Colors.black.withOpacity(0.5),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                    textAlign: TextAlign.center,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  subTitle,
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.8 + (0.2 * _animation.value)),
                    fontSize: 18,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                  ),
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 60),

                // Outlined Dismissal Button
                SizedBox(
                  width: 220,
                  height: 50,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      if (provider.isSOSActive) {
                        provider.resetSOS();
                      }
                    },
                    icon: const Icon(Icons.close_rounded, color: Colors.white),
                    label: const Text(
                      "DISMISS CRITICAL ALERT",
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12),
                    ),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: Colors.white, width: 2),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(30)),
                      // FIXED: Used translucent color constructor to resolve the compilation failure
                      backgroundColor: Colors.black.withOpacity(0.34),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}