set cur to do shell script "pmset -g | awk '/SleepDisabled/{print $2}'"
if cur is "1" then
	do shell script "pmset -a disablesleep 0" with administrator privileges
	display dialog "Lid Awake is OFF" & return & "The Mac sleeps normally when the lid closes." with title "Lid Awake" buttons {"OK"} default button 1 giving up after 4
else
	do shell script "pmset -a disablesleep 1" with administrator privileges
	display dialog "Lid Awake is ON" & return & "The Mac stays awake with the lid closed. Keep it plugged in." with title "Lid Awake" buttons {"OK"} default button 1 giving up after 4
end if

