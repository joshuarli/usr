##! Print the running XSH executable and its module path, one per line.

print applet.current_exe()?.display()
print env.get("XSH_MODULE_PATH")?
